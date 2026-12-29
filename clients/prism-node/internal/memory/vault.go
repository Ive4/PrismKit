// SPDX-License-Identifier: MIT
package memory

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

// ParsedFrontmatter captures YAML frontmatter metadata and note body.
type ParsedFrontmatter struct {
	NoteType       string
	Tags           []string
	Aliases        []string
	Confidence     string
	Reviewed       bool
	Created        string
	Updated        string
	Sources        []string
	PresentKeys    map[string]bool
	HasFrontmatter bool
	Body           string
}

// ParsedWikilink captures a parsed [[target|alias]] reference.
type ParsedWikilink struct {
	RawTarget string
	Target    string
	Alias     string
}

// GitResult captures stdout, stderr, exit code, and timeout state for a git subprocess.
type GitResult struct {
	ExitCode int
	Stdout   string
	Stderr   string
	TimedOut bool
}

var wikilinkRe = regexp.MustCompile(`\[\[([^\[\]]+)\]\]`)

// ClassifyLayer maps a Vault-relative path to its canonical knowledge layer.
func ClassifyLayer(relPath string) string {
	n := NormalizeRelativePath(relPath)
	switch {
	case strings.HasPrefix(n, "10-Wiki/"):
		return LayerWiki
	case strings.HasPrefix(n, "20-Memory/"):
		return LayerMemory
	case strings.HasPrefix(n, "Learning/"):
		return LayerLearning
	case strings.HasPrefix(n, "00-Raw/"):
		return LayerRaw
	case strings.HasPrefix(n, "90-Templates/"):
		return LayerTemplates
	default:
		return LayerRoot
	}
}

// NormalizeRelativePath converts Windows separators to forward slashes and trims leading "./" or "/".
func NormalizeRelativePath(p string) string {
	s := strings.ReplaceAll(p, `\`, "/")
	for strings.HasPrefix(s, "./") {
		s = s[2:]
	}
	for strings.HasPrefix(s, "/") {
		s = s[1:]
	}
	return s
}

// ExactLineCount counts lines consistently across LF, CRLF, and CR endings (ignoring one trailing newline).
func ExactLineCount(text string) int {
	if text == "" {
		return 0
	}
	norm := strings.ReplaceAll(text, "\r\n", "\n")
	norm = strings.ReplaceAll(norm, "\r", "\n")
	lines := strings.Split(norm, "\n")
	if strings.HasSuffix(norm, "\n") && len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	return len(lines)
}

// HotLineCount returns the exact line count of 20-Memory/hot.md (0 if absent).
func HotLineCount(vaultPath string) int {
	data, err := os.ReadFile(filepath.Join(vaultPath, "20-Memory", "hot.md"))
	if err != nil {
		return 0
	}
	return ExactLineCount(string(data))
}

// VaultExists reports whether vaultPath points to an existing directory.
func VaultExists(vaultPath string) bool {
	trimmed := strings.TrimSpace(vaultPath)
	if trimmed == "" {
		return false
	}
	info, err := os.Stat(trimmed)
	return err == nil && info.IsDir()
}

// IsGitRepository reports whether vaultPath contains a .git directory or file.
func IsGitRepository(vaultPath string) bool {
	trimmed := strings.TrimSpace(vaultPath)
	if trimmed == "" {
		return false
	}
	_, err := os.Stat(filepath.Join(trimmed, ".git"))
	return err == nil
}

// ParseFrontmatter parses a YAML frontmatter block without external dependencies.
func ParseFrontmatter(rawText string) ParsedFrontmatter {
	text := strings.ReplaceAll(rawText, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	res := ParsedFrontmatter{
		PresentKeys: map[string]bool{},
		Body:        text,
	}
	if !strings.HasPrefix(text, "---\n") && text != "---" {
		return res
	}
	lines := strings.Split(text, "\n")
	if len(lines) == 0 || lines[0] != "---" {
		return res
	}
	closingIdx := -1
	for i := 1; i < len(lines); i++ {
		tr := strings.TrimSpace(lines[i])
		if tr == "---" || tr == "..." {
			closingIdx = i
			break
		}
	}
	if closingIdx < 0 {
		return res
	}
	res.HasFrontmatter = true
	activeListKey := ""
	appendList := func(val, key string) {
		cleaned := stripQuotes(strings.TrimSpace(val))
		if cleaned == "" {
			return
		}
		switch key {
		case "tags":
			res.Tags = append(res.Tags, cleaned)
		case "aliases":
			res.Aliases = append(res.Aliases, cleaned)
		case "sources":
			res.Sources = append(res.Sources, cleaned)
		}
	}

	for _, line := range lines[1:closingIdx] {
		tr := strings.TrimSpace(line)
		if tr == "" || strings.HasPrefix(tr, "#") {
			continue
		}
		if strings.HasPrefix(tr, "- ") || tr == "-" {
			if activeListKey != "" {
				item := ""
				if len(tr) >= 2 {
					item = tr[2:]
				}
				appendList(item, activeListKey)
			}
			continue
		}
		colonIdx := strings.IndexByte(line, ':')
		if colonIdx < 0 {
			activeListKey = ""
			continue
		}
		key := strings.ToLower(strings.TrimSpace(line[:colonIdx]))
		rawVal := strings.TrimSpace(line[colonIdx+1:])
		res.PresentKeys[key] = true

		if rawVal == "" {
			if key == "tags" || key == "aliases" || key == "sources" {
				activeListKey = key
			} else {
				activeListKey = ""
			}
			continue
		}
		activeListKey = ""
		if strings.HasPrefix(rawVal, "[") && strings.HasSuffix(rawVal, "]") {
			inner := rawVal[1 : len(rawVal)-1]
			for _, part := range strings.Split(inner, ",") {
				appendList(part, key)
			}
			continue
		}
		val := stripQuotes(rawVal)
		switch key {
		case "type":
			res.NoteType = val
		case "confidence":
			res.Confidence = strings.ToLower(val)
		case "reviewed":
			low := strings.ToLower(val)
			res.Reviewed = low == "true" || low == "yes"
		case "created":
			res.Created = val
		case "updated":
			res.Updated = val
		case "tags":
			if val != "" {
				res.Tags = append(res.Tags, val)
			}
		case "aliases":
			if val != "" {
				res.Aliases = append(res.Aliases, val)
			}
		case "sources":
			if val != "" {
				res.Sources = append(res.Sources, val)
			}
		}
	}

	if closingIdx+1 < len(lines) {
		res.Body = strings.Trim(strings.Join(lines[closingIdx+1:], "\n"), "\n")
	} else {
		res.Body = ""
	}
	return res
}

// ExtractTitle returns the first H1 heading or falls back to the filename stem.
func ExtractTitle(body, fallbackPath string) string {
	norm := strings.ReplaceAll(body, "\r\n", "\n")
	for _, line := range strings.Split(norm, "\n") {
		tr := strings.TrimSpace(line)
		if strings.HasPrefix(tr, "# ") {
			heading := strings.TrimSpace(tr[2:])
			if heading != "" {
				return heading
			}
		}
	}
	base := path.Base(NormalizeRelativePath(fallbackPath))
	if strings.HasSuffix(strings.ToLower(base), ".md") {
		return base[:len(base)-3]
	}
	return base
}

func stripQuotes(val string) string {
	s := strings.TrimSpace(val)
	if len(s) >= 2 {
		if (s[0] == '"' && s[len(s)-1] == '"') || (s[0] == '\'' && s[len(s)-1] == '\'') {
			s = s[1 : len(s)-1]
		}
	}
	return strings.TrimSpace(s)
}

// StripCodeBlocksAndInlineCode removes fenced code blocks (``` / ~~~) and inline `code` spans.
func StripCodeBlocksAndInlineCode(text string) string {
	norm := strings.ReplaceAll(text, "\r\n", "\n")
	norm = strings.ReplaceAll(norm, "\r", "\n")
	lines := strings.Split(norm, "\n")
	out := make([]string, 0, len(lines))
	inFence := false
	fenceChar := byte(0)

	for _, line := range lines {
		tr := strings.TrimSpace(line)
		if !inFence {
			if strings.HasPrefix(tr, "```") {
				inFence = true
				fenceChar = '`'
				continue
			}
			if strings.HasPrefix(tr, "~~~") {
				inFence = true
				fenceChar = '~'
				continue
			}
			out = append(out, stripInlineCodeSpans(line))
		} else {
			if (fenceChar == '`' && strings.HasPrefix(tr, "```")) ||
				(fenceChar == '~' && strings.HasPrefix(tr, "~~~")) {
				inFence = false
			}
		}
	}
	return strings.Join(out, "\n")
}

func stripInlineCodeSpans(line string) string {
	var b strings.Builder
	b.Grow(len(line))
	inCode := false
	for _, r := range line {
		if r == '`' {
			inCode = !inCode
			continue
		}
		if !inCode {
			b.WriteRune(r)
		}
	}
	return b.String()
}

// ExtractWikilinks extracts deduplicated [[target|alias]] wikilinks outside code blocks.
func ExtractWikilinks(text string) []ParsedWikilink {
	cleaned := StripCodeBlocksAndInlineCode(text)
	matches := wikilinkRe.FindAllStringSubmatch(cleaned, -1)
	seen := make(map[string]bool, len(matches))
	results := make([]ParsedWikilink, 0, len(matches))

	for _, m := range matches {
		if len(m) < 2 {
			continue
		}
		rawInner := strings.TrimSpace(m[1])
		if rawInner == "" {
			continue
		}
		targetPart := rawInner
		aliasPart := ""
		if idx := strings.Index(rawInner, `\|`); idx >= 0 {
			targetPart = strings.TrimSpace(rawInner[:idx])
			aliasPart = strings.TrimSpace(rawInner[idx+2:])
		} else if idx := strings.IndexByte(rawInner, '|'); idx >= 0 {
			targetPart = strings.TrimSpace(rawInner[:idx])
			aliasPart = strings.TrimSpace(rawInner[idx+1:])
		}
		baseTarget := targetPart
		if idx := strings.IndexByte(targetPart, '#'); idx >= 0 {
			baseTarget = strings.TrimSpace(targetPart[:idx])
		}
		if baseTarget == "" {
			continue
		}
		if seen[rawInner] {
			continue
		}
		seen[rawInner] = true
		results = append(results, ParsedWikilink{
			RawTarget: rawInner,
			Target:    NormalizeRelativePath(baseTarget),
			Alias:     aliasPart,
		})
	}
	return results
}

// ResolveWikilinkTarget resolves a wikilink target using exact path, case-insensitive path, stem, or alias.
func ResolveWikilinkTarget(
	target string,
	exactPaths map[string]bool,
	lowerPathMap map[string]string,
	lowerStemMap map[string][]string,
	lowerAliasMap map[string]string,
) string {
	norm := NormalizeRelativePath(target)
	if norm == "" {
		return ""
	}
	if exactPaths[norm] {
		return norm
	}
	low := strings.ToLower(norm)
	if !strings.HasSuffix(low, ".md") {
		if exactPaths[norm+".md"] {
			return norm + ".md"
		}
	}
	if hit, ok := lowerPathMap[low]; ok {
		return hit
	}
	if !strings.HasSuffix(low, ".md") {
		if hit, ok := lowerPathMap[low+".md"]; ok {
			return hit
		}
	}
	stem := low
	if strings.HasSuffix(stem, ".md") {
		stem = stem[:len(stem)-3]
	}
	last := path.Base(stem)
	if hits := lowerStemMap[last]; len(hits) > 0 {
		cp := append([]string(nil), hits...)
		sort.Strings(cp)
		return cp[0]
	}
	if hit, ok := lowerAliasMap[low]; ok {
		return hit
	}
	if hit, ok := lowerAliasMap[last]; ok {
		return hit
	}
	return ""
}

// ListVaultRawFiles returns sorted relative paths under 00-Raw/ excluding 00-Raw/assets/ and dotfiles.
func ListVaultRawFiles(vaultPath string) []string {
	rawRoot := filepath.Join(vaultPath, "00-Raw")
	info, err := os.Stat(rawRoot)
	if err != nil || !info.IsDir() {
		return []string{}
	}
	var results []string
	_ = filepath.WalkDir(rawRoot, func(p string, d fs.DirEntry, werr error) error {
		if werr != nil {
			return nil
		}
		name := d.Name()
		if strings.HasPrefix(name, ".") {
			if d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if d.IsDir() {
			return nil
		}
		rel, rerr := filepath.Rel(vaultPath, p)
		if rerr != nil {
			return nil
		}
		norm := NormalizeRelativePath(rel)
		if strings.HasPrefix(norm, "00-Raw/assets/") {
			return nil
		}
		results = append(results, norm)
		return nil
	})
	sort.Strings(results)
	if results == nil {
		return []string{}
	}
	return results
}

// RecentLogActivity parses the latest entries from <vault>/log.md into ActivityItems (newest first).
func RecentLogActivity(vaultPath string, limit int) []ActivityItem {
	if limit <= 0 {
		limit = 12
	}
	data, err := os.ReadFile(filepath.Join(vaultPath, "log.md"))
	if err != nil {
		return []ActivityItem{}
	}
	text := strings.ReplaceAll(string(data), "\r\n", "\n")
	lines := strings.Split(text, "\n")
	var items []ActivityItem
	curHeader := ""
	commitRe := regexp.MustCompile(`\b([0-9a-f]{7,40})\b`)
	for _, raw := range lines {
		tr := strings.TrimSpace(raw)
		if tr == "" || strings.HasPrefix(tr, "# ") || tr == "---" {
			continue
		}
		if strings.HasPrefix(tr, "## ") {
			// Heading format e.g. "## [2026-12-28] daily | ..."
			head := strings.TrimSpace(tr[3:])
			ts, summary := parseLogLine(head)
			curHeader = ts
			if summary != "" {
				item := ActivityItem{Timestamp: ts, Summary: summary, Kind: classifyLogKind(head)}
				if m := commitRe.FindStringSubmatch(summary); len(m) > 1 {
					item.CommitHash = m[1]
				}
				items = append(items, item)
			}
			continue
		}
		if strings.HasPrefix(tr, "- ") || strings.HasPrefix(tr, "* ") {
			body := strings.TrimSpace(tr[2:])
			ts, summary := parseLogLine(body)
			if ts == "" {
				ts = curHeader
			}
			if summary != "" {
				item := ActivityItem{Timestamp: ts, Summary: summary, Kind: classifyLogKind(body)}
				if m := commitRe.FindStringSubmatch(summary); len(m) > 1 {
					item.CommitHash = m[1]
				}
				items = append(items, item)
			}
		}
	}
	// Reverse so newest entries appear first.
	for i, j := 0, len(items)-1; i < j; i, j = i+1, j-1 {
		items[i], items[j] = items[j], items[i]
	}
	if len(items) > limit {
		items = items[:limit]
	}
	if items == nil {
		return []ActivityItem{}
	}
	return items
}

var logDateRe = regexp.MustCompile(`^\[?(\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2})?)\]?\s*(?:[-|:·]\s*)?(.*)$`)

func parseLogLine(s string) (ts, summary string) {
	if m := logDateRe.FindStringSubmatch(strings.TrimSpace(s)); len(m) == 3 {
		return m[1], strings.TrimSpace(m[2])
	}
	return "", strings.TrimSpace(s)
}

func classifyLogKind(s string) string {
	low := strings.ToLower(s)
	switch {
	case strings.Contains(low, "weekly"):
		return "weekly"
	case strings.Contains(low, "daily"):
		return "daily"
	case strings.Contains(low, "propose") || strings.Contains(low, "inbox"):
		return "inbox"
	case strings.Contains(low, "lint"):
		return "lint"
	default:
		return "log"
	}
}

// RunLint performs all 7 deterministic zero-LLM checks across the Vault.
func RunLint(
	vaultPath string,
	notes []NoteRecord,
	linksBySource map[string][]LinkInfo,
	incomingCounts map[string]int,
	hotMaxLines int,
) LintReport {
	if hotMaxLines <= 0 {
		hotMaxLines = 50
	}
	hotLines := HotLineCount(vaultPath)
	notePaths := make(map[string]bool, len(notes))
	var wikiNotes []NoteRecord
	var referencedBuf strings.Builder

	for _, n := range notes {
		notePaths[n.Path] = true
		if n.Layer == LayerWiki || strings.HasPrefix(n.Path, "10-Wiki/") {
			wikiNotes = append(wikiNotes, n)
			if len(n.Sources) > 0 {
				referencedBuf.WriteString(strings.Join(n.Sources, "\n"))
				referencedBuf.WriteByte('\n')
			}
			if strings.HasPrefix(n.Path, "10-Wiki/sources/") && n.Body != "" {
				referencedBuf.WriteString(n.Body)
				referencedBuf.WriteByte('\n')
			}
		}
	}
	sort.Slice(wikiNotes, func(i, j int) bool { return wikiNotes[i].Path < wikiNotes[j].Path })
	referencedCorpus := referencedBuf.String()

	issues := []LintIssue{}

	// 1. Unprocessed 00-Raw/ files
	rawFiles := ListVaultRawFiles(vaultPath)
	unprocessedRaw := []string{}
	for _, rawPath := range rawFiles {
		filename := path.Base(rawPath)
		if !strings.Contains(referencedCorpus, rawPath) && !strings.Contains(referencedCorpus, filename) {
			unprocessedRaw = append(unprocessedRaw, rawPath)
			issues = append(issues, LintIssue{
				ID:       "raw:" + rawPath,
				Category: "unprocessed_raw",
				Severity: "warning",
				Path:     rawPath,
				Message:  "Raw file not referenced by any 10-Wiki/sources/ summary",
				Detail:   rawPath,
			})
		}
	}

	// 2. Broken wikilinks (skip templates)
	brokenLinks := []LintIssue{}
	sources := make([]string, 0, len(linksBySource))
	for src := range linksBySource {
		sources = append(sources, src)
	}
	sort.Strings(sources)
	for _, src := range sources {
		if strings.HasPrefix(src, "90-Templates/") || strings.HasPrefix(src, "Learning/04-Learning-Templates/") {
			continue
		}
		for _, link := range linksBySource[src] {
			if !link.Exists {
				iss := LintIssue{
					ID:       fmt.Sprintf("broken:%s:%s", src, link.RawTarget),
					Category: "broken_link",
					Severity: "error",
					Path:     src,
					Message:  fmt.Sprintf("Broken wikilink: [[%s]]", link.Target),
					Detail:   link.RawTarget,
				}
				brokenLinks = append(brokenLinks, iss)
				issues = append(issues, iss)
			}
		}
	}

	// 3. Orphan notes in 10-Wiki/ (exclude overview.md)
	orphanNotes := []string{}
	for _, n := range wikiNotes {
		if n.Path == "10-Wiki/overview.md" {
			continue
		}
		if incomingCounts[n.Path] == 0 {
			orphanNotes = append(orphanNotes, n.Path)
			issues = append(issues, LintIssue{
				ID:       "orphan:" + n.Path,
				Category: "orphan_note",
				Severity: "warning",
				Path:     n.Path,
				Message:  "Wiki note has zero incoming links",
				Detail:   n.Title,
			})
		}
	}

	// 4. Unindexed 10-Wiki/ notes (not linked from index.md)
	unindexedWiki := []string{}
	if notePaths["index.md"] {
		indexOut := map[string]bool{}
		for _, l := range linksBySource["index.md"] {
			if l.ResolvedPath != "" {
				indexOut[l.ResolvedPath] = true
			}
		}
		for _, n := range wikiNotes {
			if !indexOut[n.Path] {
				unindexedWiki = append(unindexedWiki, n.Path)
				issues = append(issues, LintIssue{
					ID:       "unindexed:" + n.Path,
					Category: "unindexed_wiki",
					Severity: "warning",
					Path:     n.Path,
					Message:  "Wiki note is not linked from index.md",
					Detail:   n.Title,
				})
			}
		}
	}

	// 5. Missing frontmatter fields in 10-Wiki/
	missingFM := []LintIssue{}
	requiredWikiFields := []string{"type", "tags", "aliases", "confidence", "reviewed", "created", "updated", "sources"}
	overviewFields := []string{"type", "reviewed", "updated"}
	for _, n := range wikiNotes {
		raw, err := os.ReadFile(filepath.Join(vaultPath, filepath.FromSlash(n.Path)))
		if err != nil {
			continue
		}
		parsed := ParseFrontmatter(string(raw))
		needed := requiredWikiFields
		if n.Path == "10-Wiki/overview.md" {
			needed = overviewFields
		}
		var missing []string
		for _, k := range needed {
			if !parsed.PresentKeys[k] {
				missing = append(missing, k)
			}
		}
		if !parsed.HasFrontmatter || len(missing) > 0 {
			detail := "missing frontmatter block"
			if parsed.HasFrontmatter {
				detail = "missing: " + strings.Join(missing, ", ")
			}
			iss := LintIssue{
				ID:       "fm:" + n.Path,
				Category: "missing_frontmatter",
				Severity: "warning",
				Path:     n.Path,
				Message:  "Wiki frontmatter incomplete",
				Detail:   detail,
			}
			missingFM = append(missingFM, iss)
			issues = append(issues, iss)
		}
	}

	// 6. Low confidence notes
	lowConf := []string{}
	for _, n := range notes {
		if strings.ToLower(n.Confidence) == "low" {
			lowConf = append(lowConf, n.Path)
			issues = append(issues, LintIssue{
				ID:       "lowconf:" + n.Path,
				Category: "low_confidence",
				Severity: "info",
				Path:     n.Path,
				Message:  "Note marked with confidence: low",
				Detail:   n.Title,
			})
		}
	}

	// 7. hot.md line count limit
	if hotLines > hotMaxLines {
		issues = append(issues, LintIssue{
			ID:       "hot:limit",
			Category: "hot_over_limit",
			Severity: "error",
			Path:     "20-Memory/hot.md",
			Message:  fmt.Sprintf("hot.md has %d lines (limit: %d)", hotLines, hotMaxLines),
			Detail:   fmt.Sprintf("%d/%d", hotLines, hotMaxLines),
		})
	}

	health := "ok"
	for _, iss := range issues {
		if iss.Severity == "error" {
			health = "error"
			break
		}
		if iss.Severity == "warning" {
			health = "warning"
		}
	}

	return LintReport{
		OK:                 true,
		CheckedAtMs:        time.Now().UnixMilli(),
		VaultPath:          vaultPath,
		NoteCount:          len(notes),
		HotLineCount:       hotLines,
		HotMaxLines:        hotMaxLines,
		UnprocessedRaw:     unprocessedRaw,
		BrokenLinks:        brokenLinks,
		OrphanNotes:        orphanNotes,
		UnindexedWiki:      unindexedWiki,
		MissingFrontmatter: missingFM,
		LowConfidence:      lowConf,
		Issues:             issues,
		HealthLevel:        health,
	}
}

// RunGit executes git inside vaultPath with timeout, non-interactive env, and hidden console on Windows.
func RunGit(vaultPath string, args []string, timeout time.Duration) GitResult {
	if timeout <= 0 {
		timeout = 15 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	gitArgs := append([]string{"-C", vaultPath}, args...)
	cmd := exec.CommandContext(ctx, "git", gitArgs...)
	hideWindow(cmd)
	env := os.Environ()
	env = append(env, "GIT_TERMINAL_PROMPT=0", "LC_ALL=C")
	cmd.Env = env

	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr

	err := cmd.Run()
	if ctx.Err() == context.DeadlineExceeded {
		return GitResult{ExitCode: -1, Stdout: stdout.String(), Stderr: stderr.String(), TimedOut: true}
	}
	exitCode := 0
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			exitCode = exitErr.ExitCode()
		} else {
			return GitResult{ExitCode: -1, Stdout: stdout.String(), Stderr: err.Error()}
		}
	}
	return GitResult{ExitCode: exitCode, Stdout: stdout.String(), Stderr: stderr.String()}
}

// GitBranch returns the active branch name of the Vault repository (empty if not a git repo).
func GitBranch(vaultPath string) string {
	if !IsGitRepository(vaultPath) {
		return ""
	}
	res := RunGit(vaultPath, []string{"rev-parse", "--abbrev-ref", "HEAD"}, 5*time.Second)
	if res.ExitCode != 0 {
		return ""
	}
	return strings.TrimSpace(res.Stdout)
}

type gitStatusEntry struct {
	xy      string
	path    string
	oldPath string
}

func parsePorcelainZ(raw string) []gitStatusEntry {
	parts := strings.Split(raw, "\x00")
	var entries []gitStatusEntry
	for i := 0; i < len(parts); {
		entry := parts[i]
		if len(entry) < 4 {
			i++
			continue
		}
		xy := entry[:2]
		p := NormalizeRelativePath(entry[3:])
		if strings.ContainsAny(xy, "RC") && i+1 < len(parts) {
			oldP := NormalizeRelativePath(parts[i+1])
			entries = append(entries, gitStatusEntry{xy: xy, path: p, oldPath: oldP})
			i += 2
		} else {
			entries = append(entries, gitStatusEntry{xy: xy, path: p})
			i++
		}
	}
	return entries
}

func diffHasDeletedNonEmptyLine(unifiedZeroDiff string) bool {
	var removed, added []string
	for _, line := range strings.Split(unifiedZeroDiff, "\n") {
		if strings.HasPrefix(line, "-") && !strings.HasPrefix(line, "---") {
			c := strings.TrimSpace(line[1:])
			if c != "" {
				removed = append(removed, c)
			}
		} else if strings.HasPrefix(line, "+") && !strings.HasPrefix(line, "+++") {
			c := strings.TrimSpace(line[1:])
			if c != "" {
				added = append(added, c)
			}
		}
	}
	if len(removed) == 0 {
		return false
	}
	// Tolerate EOF newline-only changes when appending to a file that lacked a trailing newline.
	remaining := append([]string(nil), added...)
	for _, rem := range removed {
		found := -1
		for i, add := range remaining {
			if add == rem {
				found = i
				break
			}
		}
		if found < 0 {
			return true
		}
		remaining = append(remaining[:found], remaining[found+1:]...)
	}
	return false
}

// VerifyVault enforces all 5 hard guardrails against the Vault working tree:
//  1. raw_readonly: 00-Raw/ tracked files cannot be modified, renamed, or deleted
//  2. learning_protected: Learning/ tracked files cannot be deleted or renamed
//  3. reviewed_append_only: reviewed: true notes cannot have lines deleted/overwritten or be deleted/renamed
//  4. hot_line_limit: 20-Memory/hot.md must stay <= hotMaxLines
//  5. log_append_only: log.md cannot be deleted/renamed or have existing lines deleted/modified
func VerifyVault(vaultPath string, hotMaxLines int) VerifyReport {
	if hotMaxLines <= 0 {
		hotMaxLines = 50
	}
	violations := []VerifyViolation{}
	hotLines := HotLineCount(vaultPath)

	// Rule 4: 20-Memory/hot.md line count limit (always checked)
	if hotLines > hotMaxLines {
		violations = append(violations, VerifyViolation{
			Rule:    RuleHotLineLimit,
			Path:    "20-Memory/hot.md",
			Message: fmt.Sprintf("20-Memory/hot.md has %d lines, exceeding limit of %d", hotLines, hotMaxLines),
		})
	}

	if !IsGitRepository(vaultPath) {
		return VerifyReport{
			OK:           true,
			Passed:       len(violations) == 0,
			VaultPath:    vaultPath,
			HotLineCount: hotLines,
			HotMaxLines:  hotMaxLines,
			ChangedFiles: []string{},
			Violations:   violations,
		}
	}

	statusRes := RunGit(vaultPath, []string{"status", "--porcelain=v1", "-z"}, 15*time.Second)
	entries := parsePorcelainZ(statusRes.Stdout)
	changed := make([]string, 0, len(entries))
	for _, e := range entries {
		changed = append(changed, e.path)
	}
	sort.Strings(changed)

	hasHead := RunGit(vaultPath, []string{"rev-parse", "--verify", "HEAD"}, 5*time.Second).ExitCode == 0

	for _, e := range entries {
		x := e.xy[0]
		y := e.xy[1]
		isMod := x == 'M' || y == 'M'
		isDel := x == 'D' || y == 'D'
		isRen := x == 'R' || y == 'R'
		isUntracked := x == '?' && y == '?'
		checkPath := e.path
		if e.oldPath != "" {
			checkPath = e.oldPath
		}

		// Rule 1: 00-Raw/ strictly read-only for existing tracked files
		if !isUntracked && (strings.HasPrefix(checkPath, "00-Raw/") || strings.HasPrefix(e.path, "00-Raw/")) {
			if isMod || isDel || isRen {
				violations = append(violations, VerifyViolation{
					Rule:    RuleRawReadOnly,
					Path:    checkPath,
					Message: "00-Raw/ is strictly read-only: tracked file was modified, renamed, or deleted",
				})
			}
		}

		// Rule 2: Learning/ asset protection (no delete or rename)
		if !isUntracked && (strings.HasPrefix(checkPath, "Learning/") || strings.HasPrefix(e.path, "Learning/")) {
			if isDel || isRen {
				violations = append(violations, VerifyViolation{
					Rule:    RuleLearningProtected,
					Path:    checkPath,
					Message: "Learning/ is protected: file was deleted or renamed",
				})
			}
		}

		// Rule 5: log.md append-only
		if hasHead && !isUntracked && (e.path == "log.md" || checkPath == "log.md") {
			if isDel || isRen {
				violations = append(violations, VerifyViolation{
					Rule:    RuleLogAppendOnly,
					Path:    "log.md",
					Message: "log.md is append-only and cannot be deleted or renamed",
				})
			} else if isMod {
				diffRes := RunGit(vaultPath, []string{"diff", "-U0", "--no-color", "HEAD", "--", "log.md"}, 15*time.Second)
				if diffHasDeletedNonEmptyLine(diffRes.Stdout) {
					violations = append(violations, VerifyViolation{
						Rule:    RuleLogAppendOnly,
						Path:    "log.md",
						Message: "log.md is append-only: existing lines were modified or deleted",
					})
				}
			}
		}

		// Rule 3: reviewed: true append-only
		if hasHead && !isUntracked && (isMod || isDel || isRen) && strings.HasSuffix(strings.ToLower(checkPath), ".md") {
			headRes := RunGit(vaultPath, []string{"show", "HEAD:" + checkPath}, 10*time.Second)
			if headRes.ExitCode == 0 {
				parsed := ParseFrontmatter(headRes.Stdout)
				if parsed.Reviewed {
					if isDel || isRen {
						violations = append(violations, VerifyViolation{
							Rule:    RuleReviewedAppendOnly,
							Path:    checkPath,
							Message: "Note marked reviewed: true cannot be deleted or renamed",
						})
					} else {
						diffRes := RunGit(vaultPath, []string{"diff", "-U0", "--no-color", "HEAD", "--", e.path}, 15*time.Second)
						if diffHasDeletedNonEmptyLine(diffRes.Stdout) {
							violations = append(violations, VerifyViolation{
								Rule:    RuleReviewedAppendOnly,
								Path:    e.path,
								Message: "Note marked reviewed: true is append-only: existing lines were deleted or overwritten",
							})
						}
					}
				}
			}
		}
	}

	return VerifyReport{
		OK:           true,
		Passed:       len(violations) == 0,
		VaultPath:    vaultPath,
		HotLineCount: hotLines,
		HotMaxLines:  hotMaxLines,
		ChangedFiles: changed,
		Violations:   violations,
	}
}

// BuildDiffReport returns Git status, per-file diff stats, unified diff, and guardrail verification.
func BuildDiffReport(vaultPath string, hotMaxLines int) DiffReport {
	verify := VerifyVault(vaultPath, hotMaxLines)
	if !IsGitRepository(vaultPath) {
		return DiffReport{
			OK:           true,
			VaultPath:    vaultPath,
			IsGitRepo:    false,
			Branch:       "",
			StatusShort:  "",
			ChangedFiles: []string{},
			Files:        []DiffFileStat{},
			UnifiedDiff:  "",
			VerifyReport: verify,
		}
	}

	branch := GitBranch(vaultPath)
	statusShort := RunGit(vaultPath, []string{"status", "--short"}, 10*time.Second).Stdout
	statusZ := RunGit(vaultPath, []string{"status", "--porcelain=v1", "-z"}, 10*time.Second).Stdout
	entries := parsePorcelainZ(statusZ)

	diffRes := RunGit(vaultPath, []string{"diff", "--no-color", "HEAD"}, 15*time.Second)
	diffText := diffRes.Stdout
	if diffRes.ExitCode != 0 {
		diffText = RunGit(vaultPath, []string{"diff", "--no-color"}, 15*time.Second).Stdout
	}
	perFileDiff := splitUnifiedDiffByFile(diffText)

	files := make([]DiffFileStat, 0, len(entries))
	for _, e := range entries {
		x := e.xy[0]
		y := e.xy[1]
		st := "M"
		isNew := false
		switch {
		case x == '?' && y == '?':
			st = "??"
			isNew = true
		case x == 'A':
			st = "A"
			isNew = true
		case x == 'D' || y == 'D':
			st = "D"
		case x == 'R' || y == 'R':
			st = "R"
		}
		stat := DiffFileStat{
			Path:   e.path,
			Status: st,
			IsNew:  isNew,
			Diff:   perFileDiff[e.path],
		}
		if stat.Diff != "" {
			stat.Additions, stat.Deletions = countDiffLines(stat.Diff)
		} else if isNew {
			if raw, err := os.ReadFile(filepath.Join(vaultPath, filepath.FromSlash(e.path))); err == nil {
				stat.Additions = ExactLineCount(string(raw))
			}
		}
		files = append(files, stat)
	}
	sort.Slice(files, func(i, j int) bool { return files[i].Path < files[j].Path })

	return DiffReport{
		OK:           true,
		VaultPath:    vaultPath,
		IsGitRepo:    true,
		Branch:       branch,
		StatusShort:  statusShort,
		ChangedFiles: verify.ChangedFiles,
		Files:        files,
		UnifiedDiff:  diffText,
		VerifyReport: verify,
	}
}

func splitUnifiedDiffByFile(unified string) map[string]string {
	out := map[string]string{}
	if strings.TrimSpace(unified) == "" {
		return out
	}
	lines := strings.Split(unified, "\n")
	var curPath string
	var buf []string
	flush := func() {
		if curPath != "" && len(buf) > 0 {
			out[curPath] = strings.Join(buf, "\n")
		}
		buf = nil
	}
	for _, line := range lines {
		if strings.HasPrefix(line, "diff --git ") {
			flush()
			curPath = ""
			parts := strings.Fields(line)
			if len(parts) >= 4 {
				p := strings.TrimPrefix(parts[3], "b/")
				curPath = NormalizeRelativePath(p)
			}
			buf = append(buf, line)
			continue
		}
		if curPath != "" || len(buf) > 0 {
			if strings.HasPrefix(line, "+++ b/") {
				curPath = NormalizeRelativePath(strings.TrimPrefix(line, "+++ b/"))
			}
			buf = append(buf, line)
		}
	}
	flush()
	return out
}

func countDiffLines(diff string) (add, del int) {
	for _, line := range strings.Split(diff, "\n") {
		if strings.HasPrefix(line, "+") && !strings.HasPrefix(line, "+++") {
			add++
		} else if strings.HasPrefix(line, "-") && !strings.HasPrefix(line, "---") {
			del++
		}
	}
	return add, del
}

// CommitChanges runs VerifyVault, stages all changes, commits, and optionally pulls+pushes.
// Returns (output, commitHash, err).
func CommitChanges(vaultPath, message string, hotMaxLines int, push bool) (string, string, error) {
	verify := VerifyVault(vaultPath, hotMaxLines)
	if !verify.Passed {
		parts := make([]string, 0, len(verify.Violations))
		for _, v := range verify.Violations {
			parts = append(parts, fmt.Sprintf("[%s] %s: %s", v.Rule, v.Path, v.Message))
		}
		return "", "", fmt.Errorf("vault guardrail check failed: %s", strings.Join(parts, "; "))
	}
	if !IsGitRepository(vaultPath) {
		return "Vault is not a git repository; watermark updated without git commit.", "", nil
	}

	addRes := RunGit(vaultPath, []string{"add", "-A"}, 15*time.Second)
	if addRes.ExitCode != 0 {
		return "", "", fmt.Errorf("git add failed: %s", strings.TrimSpace(addRes.Stderr))
	}

	staged := RunGit(vaultPath, []string{"diff", "--cached", "--quiet"}, 10*time.Second)
	output := ""
	commitHash := ""
	if staged.ExitCode != 0 {
		msg := strings.TrimSpace(message)
		if msg == "" {
			msg = "memory: daily wiki distillation"
		}
		commitRes := RunGit(vaultPath, []string{"commit", "-m", msg}, 20*time.Second)
		if commitRes.ExitCode != 0 {
			return "", "", fmt.Errorf("git commit failed: %s%s", commitRes.Stderr, commitRes.Stdout)
		}
		output = strings.TrimSpace(commitRes.Stdout)
		rev := RunGit(vaultPath, []string{"rev-parse", "--short", "HEAD"}, 5*time.Second)
		if rev.ExitCode == 0 {
			commitHash = strings.TrimSpace(rev.Stdout)
		}
	} else {
		output = "No staged changes to commit."
	}

	if push {
		pullRes := RunGit(vaultPath, []string{"pull", "--rebase", "origin", "main"}, 30*time.Second)
		if pullRes.ExitCode != 0 {
			return output, commitHash, fmt.Errorf("git pull --rebase failed: %s%s", pullRes.Stderr, pullRes.Stdout)
		}
		pushRes := RunGit(vaultPath, []string{"push", "origin", "main"}, 30*time.Second)
		if pushRes.ExitCode != 0 {
			return output, commitHash, fmt.Errorf("git push failed: %s%s", pushRes.Stderr, pushRes.Stdout)
		}
		output += "\nPushed to origin main."
	}
	return output, commitHash, nil
}

// DiscardTrackedChanges restores tracked modified/deleted files outside 00-Raw/.
func DiscardTrackedChanges(vaultPath string) (string, error) {
	if !IsGitRepository(vaultPath) {
		return "", errors.New("vault is not a git repository")
	}
	statusRes := RunGit(vaultPath, []string{"status", "--porcelain=v1", "-z"}, 15*time.Second)
	entries := parsePorcelainZ(statusRes.Stdout)
	restored := 0
	for _, e := range entries {
		if e.xy[0] == '?' && e.xy[1] == '?' {
			continue
		}
		target := e.path
		if e.oldPath != "" {
			target = e.oldPath
		}
		if strings.HasPrefix(target, "00-Raw/") {
			continue
		}
		_ = RunGit(vaultPath, []string{"reset", "HEAD", "--", e.path}, 10*time.Second)
		co := RunGit(vaultPath, []string{"checkout", "--", target}, 10*time.Second)
		if co.ExitCode == 0 {
			restored++
		}
	}
	return fmt.Sprintf("Restored %d tracked file(s).", restored), nil
}
