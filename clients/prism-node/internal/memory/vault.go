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
	"sync"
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
	if limit > 100 {
		limit = 100
	}
	data, err := os.ReadFile(filepath.Join(vaultPath, "log.md"))
	if err != nil {
		return []ActivityItem{}
	}
	text := strings.ReplaceAll(string(data), "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	lines := strings.Split(text, "\n")
	var items []ActivityItem
	curHeader := ""
	commitRe := regexp.MustCompile(`\b([0-9a-f]{7,40})\b`)
	for idx, raw := range lines {
		tr := strings.TrimSpace(raw)
		if tr == "" || strings.HasPrefix(tr, "# ") || tr == "---" {
			continue
		}
		if strings.HasPrefix(tr, "## ") {
			// Heading format e.g. "## [2026-12-28] daily | ..." or "## **2026-12-28** ..."
			head := strings.TrimSpace(tr[3:])
			ts, summary := parseLogLine(head)
			if ts != "" {
				curHeader = ts
			}
			if summary != "" {
				item := ActivityItem{
					ID:        fmt.Sprintf("log-%d-%s", idx, ts),
					Timestamp: ts,
					Summary:   summary,
					Kind:      classifyLogKind(head),
				}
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
				item := ActivityItem{
					ID:        fmt.Sprintf("log-%d-%s", idx, ts),
					Timestamp: ts,
					Summary:   summary,
					Kind:      classifyLogKind(body),
				}
				if m := commitRe.FindStringSubmatch(summary); len(m) > 1 {
					item.CommitHash = m[1]
				}
				items = append(items, item)
			}
			continue
		}
		ts, summary := parseLogLine(tr)
		if ts == "" {
			ts = curHeader
		}
		if summary != "" {
			item := ActivityItem{
				ID:        fmt.Sprintf("log-%d-%s", idx, ts),
				Timestamp: ts,
				Summary:   summary,
				Kind:      classifyLogKind(tr),
			}
			if m := commitRe.FindStringSubmatch(summary); len(m) > 1 {
				item.CommitHash = m[1]
			}
			items = append(items, item)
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

var logDateRe = regexp.MustCompile(`^(?:\[?(\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2})?)\]?\s*(?:\*\*)?(?:[:|·—-]\s*)?|\*\*(\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2})?)\*\*\s*(?:[:|·—-]\s*)?)(.+)$`)

func parseLogLine(s string) (ts, summary string) {
	trimmed := strings.TrimSpace(s)
	if m := logDateRe.FindStringSubmatch(trimmed); len(m) == 4 {
		ts = m[1]
		if ts == "" {
			ts = m[2]
		}
		summary = strings.TrimSpace(m[3])
	} else {
		summary = trimmed
	}
	if strings.HasPrefix(summary, "- ") || strings.HasPrefix(summary, "* ") {
		summary = strings.TrimSpace(summary[2:])
	} else if strings.HasPrefix(summary, "## ") {
		summary = strings.TrimSpace(summary[3:])
	}
	summary = strings.ReplaceAll(summary, "**", "")
	summary = strings.TrimSpace(summary)
	return ts, summary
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
		if isRawGuardrailPath(target) {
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

// Parallel Worktree Isolation & Deterministic 3-Way Merge

var worktreeMu sync.Mutex

// WorktreeFileChange captures a single added or modified file inside an isolated Git worktree.
type WorktreeFileChange struct {
	Path             string
	Data             []byte
	BaseData         []byte
	HasBase          bool
	AppendedLogLines []string
	HasAppendedLog   bool
}

// WorktreeRename captures a renamed file inside an isolated Git worktree.
type WorktreeRename struct {
	OldPath  string
	NewPath  string
	Data     []byte
	BaseData []byte
	HasBase  bool
}

// WorktreeDelta summarizes all safe file changes produced inside an isolated worktree relative to BaseCommit.
type WorktreeDelta struct {
	BaseCommit    string
	AddedFiles    []WorktreeFileChange
	ModifiedFiles []WorktreeFileChange
	DeletedFiles  []string
	RenamedFiles  []WorktreeRename
}

// IsEmpty reports whether the delta contains no file operations.
func (d WorktreeDelta) IsEmpty() bool {
	return len(d.AddedFiles) == 0 && len(d.ModifiedFiles) == 0 && len(d.DeletedFiles) == 0 && len(d.RenamedFiles) == 0
}

// Worktree merge outcome constants.
const (
	WorktreeMergeMerged   = "merged"
	WorktreeMergeConflict = "conflict"
	WorktreeMergeFailed   = "failed"
)

// WorktreeMergeResult reports the outcome of merging a WorktreeDelta into the main Vault working tree.
type WorktreeMergeResult struct {
	Status        string   `json:"status"`
	AppliedPaths  []string `json:"applied_paths,omitempty"`
	CreatedPaths  []string `json:"created_paths,omitempty"`
	ConflictPaths []string `json:"conflict_paths,omitempty"`
	ErrorMessage  string   `json:"error_message,omitempty"`
}

// UntrackedVaultFiles returns the set of safe, non-00-Raw untracked relative paths in vaultPath.
func UntrackedVaultFiles(vaultPath string) map[string]bool {
	out := make(map[string]bool)
	if !IsGitRepository(vaultPath) {
		return out
	}
	statusRes := RunGit(vaultPath, []string{"status", "--porcelain=v1", "-z", "--untracked-files=all"}, 15*time.Second)
	if statusRes.ExitCode != 0 {
		return out
	}
	for _, e := range parsePorcelainZ(statusRes.Stdout) {
		if e.xy[0] != '?' || e.xy[1] != '?' {
			continue
		}
		norm := NormalizeRelativePath(e.path)
		if !isSafeRelativeVaultPath(norm) || isRawGuardrailPath(norm) {
			continue
		}
		out[norm] = true
	}
	return out
}

// RemoveCreatedVaultFiles removes only the specified paths if they are safe, outside 00-Raw/,
// and currently untracked in Git (so restored tracked files and unrelated user files are untouched).
func RemoveCreatedVaultFiles(vaultPath string, relPaths []string) int {
	if len(relPaths) == 0 || !IsGitRepository(vaultPath) {
		return 0
	}
	untracked := UntrackedVaultFiles(vaultPath)
	if len(untracked) == 0 {
		return 0
	}
	removed := 0
	seen := make(map[string]bool, len(relPaths))
	for _, raw := range relPaths {
		norm := NormalizeRelativePath(raw)
		if norm == "" || seen[norm] {
			continue
		}
		seen[norm] = true
		if !isSafeRelativeVaultPath(norm) || isRawGuardrailPath(norm) || !untracked[norm] {
			continue
		}
		absPath := filepath.Join(vaultPath, filepath.FromSlash(norm))
		if err := os.Remove(absPath); err == nil {
			removed++
		}
	}
	return removed
}

// Merged reports whether the delta merged cleanly into the main Vault.
func (r WorktreeMergeResult) Merged() bool { return r.Status == WorktreeMergeMerged }

// HasConflict reports whether the merge rolled back due to conflicting edits.
func (r WorktreeMergeResult) HasConflict() bool { return r.Status == WorktreeMergeConflict }

// RunGitRawData executes git inside vaultPath and returns raw stdout bytes (binary-safe).
func RunGitRawData(vaultPath string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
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
		return nil, fmt.Errorf("git %s timed out", strings.Join(args, " "))
	}
	if err != nil {
		detail := strings.TrimSpace(stderr.String())
		if detail == "" {
			detail = err.Error()
		}
		return nil, fmt.Errorf("git %s failed: %s", strings.Join(args, " "), detail)
	}
	return stdout.Bytes(), nil
}

// HeadCommitFullHash returns the full SHA of HEAD, or an error if unavailable.
func HeadCommitFullHash(vaultPath string) (string, error) {
	if !IsGitRepository(vaultPath) {
		return "", errors.New("vault is not a git repository")
	}
	res := RunGit(vaultPath, []string{"rev-parse", "--verify", "HEAD"}, 5*time.Second)
	if res.ExitCode != 0 {
		detail := strings.TrimSpace(res.Stderr)
		if detail == "" {
			detail = "HEAD not found"
		}
		return "", errors.New(detail)
	}
	hash := strings.TrimSpace(res.Stdout)
	if hash == "" {
		return "", errors.New("empty HEAD commit hash")
	}
	return hash, nil
}

// HeadCommitShortHash returns the abbreviated SHA of HEAD, or an error if unavailable.
func HeadCommitShortHash(vaultPath string) (string, error) {
	if !IsGitRepository(vaultPath) {
		return "", errors.New("vault is not a git repository")
	}
	res := RunGit(vaultPath, []string{"rev-parse", "--short", "HEAD"}, 5*time.Second)
	if res.ExitCode != 0 {
		detail := strings.TrimSpace(res.Stderr)
		if detail == "" {
			detail = "HEAD not found"
		}
		return "", errors.New(detail)
	}
	hash := strings.TrimSpace(res.Stdout)
	if hash == "" {
		return "", errors.New("empty HEAD short commit hash")
	}
	return hash, nil
}

// CreateDetachedWorktree creates a detached Git worktree at worktreePath checked out at baseCommit.
func CreateDetachedWorktree(vaultPath, baseCommit, worktreePath string) error {
	worktreeMu.Lock()
	defer worktreeMu.Unlock()

	if err := os.MkdirAll(filepath.Dir(worktreePath), 0o755); err != nil {
		return fmt.Errorf("create worktree parent directory: %w", err)
	}
	if _, err := os.Stat(worktreePath); err == nil {
		_ = RunGit(vaultPath, []string{"worktree", "remove", "--force", worktreePath}, 15*time.Second)
		_ = os.RemoveAll(worktreePath)
	}
	res := RunGit(vaultPath, []string{"worktree", "add", "--detach", worktreePath, baseCommit}, 30*time.Second)
	if res.ExitCode != 0 {
		return fmt.Errorf("git worktree add failed: %s%s", res.Stderr, res.Stdout)
	}
	return nil
}

// RemoveWorktree forcefully removes a detached Git worktree and prunes stale admin metadata.
func RemoveWorktree(vaultPath, worktreePath string) error {
	worktreeMu.Lock()
	defer worktreeMu.Unlock()

	res := RunGit(vaultPath, []string{"worktree", "remove", "--force", worktreePath}, 20*time.Second)
	var removeErr error
	if _, err := os.Stat(worktreePath); err == nil {
		removeErr = os.RemoveAll(worktreePath)
	}
	_ = RunGit(vaultPath, []string{"worktree", "prune"}, 15*time.Second)
	if res.ExitCode != 0 && removeErr != nil {
		return fmt.Errorf("git worktree remove failed: %s (rm: %v)", strings.TrimSpace(res.Stderr), removeErr)
	}
	return removeErr
}

// PruneStaleWorktrees removes stale detached worktree entries tracked by Git for vaultPath.
func PruneStaleWorktrees(vaultPath string) error {
	worktreeMu.Lock()
	defer worktreeMu.Unlock()

	if !IsGitRepository(vaultPath) {
		return nil
	}
	res := RunGit(vaultPath, []string{"worktree", "prune"}, 15*time.Second)
	if res.ExitCode != 0 {
		return fmt.Errorf("git worktree prune failed: %s%s", res.Stderr, res.Stdout)
	}
	return nil
}

func isSafeRelativeVaultPath(relativePath string) bool {
	normalized := NormalizeRelativePath(relativePath)
	if normalized == "" || strings.HasPrefix(normalized, "/") {
		return false
	}
	if strings.Contains(normalized, "\x00") {
		return false
	}
	// Reject Windows drive-letter prefixes such as "C:/foo".
	if len(normalized) >= 2 && normalized[1] == ':' && ((normalized[0] >= 'a' && normalized[0] <= 'z') || (normalized[0] >= 'A' && normalized[0] <= 'Z')) {
		return false
	}
	for _, part := range strings.Split(normalized, "/") {
		if part == ".." || part == "." {
			return false
		}
	}
	return true
}

func isRawGuardrailPath(relativePath string) bool {
	norm := strings.ToLower(NormalizeRelativePath(relativePath))
	return norm == "00-raw" || strings.HasPrefix(norm, "00-raw/")
}

func extractAppendedLogLines(unifiedZeroDiff string) []string {
	var lines []string
	for _, rawLine := range strings.Split(unifiedZeroDiff, "\n") {
		if strings.HasPrefix(rawLine, "+") && !strings.HasPrefix(rawLine, "+++") {
			lines = append(lines, rawLine[1:])
		}
	}
	return lines
}

// ExtractWorktreeDelta extracts all added, modified, deleted, and renamed files from a detached worktree.
// Paths escaping the Vault or touching 00-Raw/ are ignored as a hard guardrail.
func ExtractWorktreeDelta(worktreePath, baseCommit string) (WorktreeDelta, error) {
	delta := WorktreeDelta{BaseCommit: baseCommit}
	statusRes := RunGit(worktreePath, []string{"status", "--porcelain=v1", "-z", "--untracked-files=all"}, 15*time.Second)
	if statusRes.ExitCode != 0 {
		return delta, fmt.Errorf("git status failed: %s%s", statusRes.Stderr, statusRes.Stdout)
	}
	entries := parsePorcelainZ(statusRes.Stdout)
	for _, e := range entries {
		if !isSafeRelativeVaultPath(e.path) || isRawGuardrailPath(e.path) {
			continue
		}
		x := e.xy[0]
		y := e.xy[1]
		isUntracked := x == '?' && y == '?'
		isAdded := x == 'A' || y == 'A'
		isDeleted := x == 'D' || y == 'D'
		isRenamed := x == 'R' || y == 'R'

		switch {
		case isRenamed && e.oldPath != "":
			if !isSafeRelativeVaultPath(e.oldPath) || isRawGuardrailPath(e.oldPath) {
				continue
			}
			data, err := os.ReadFile(filepath.Join(worktreePath, filepath.FromSlash(e.path)))
			if err != nil {
				continue
			}
			baseData, baseErr := RunGitRawData(worktreePath, "show", baseCommit+":"+e.oldPath)
			delta.RenamedFiles = append(delta.RenamedFiles, WorktreeRename{
				OldPath:  e.oldPath,
				NewPath:  e.path,
				Data:     data,
				BaseData: baseData,
				HasBase:  baseErr == nil,
			})

		case isDeleted:
			delta.DeletedFiles = append(delta.DeletedFiles, e.path)

		case isUntracked || isAdded:
			data, err := os.ReadFile(filepath.Join(worktreePath, filepath.FromSlash(e.path)))
			if err != nil {
				continue
			}
			delta.AddedFiles = append(delta.AddedFiles, WorktreeFileChange{
				Path: e.path,
				Data: data,
			})

		default:
			data, err := os.ReadFile(filepath.Join(worktreePath, filepath.FromSlash(e.path)))
			if err != nil {
				continue
			}
			baseData, baseErr := RunGitRawData(worktreePath, "show", baseCommit+":"+e.path)
			change := WorktreeFileChange{
				Path:     e.path,
				Data:     data,
				BaseData: baseData,
				HasBase:  baseErr == nil,
			}
			if e.path == "log.md" {
				diffRes := RunGit(worktreePath, []string{"diff", "-U0", "--no-color", baseCommit, "--", "log.md"}, 15*time.Second)
				if diffRes.ExitCode == 0 {
					change.AppendedLogLines = extractAppendedLogLines(diffRes.Stdout)
					change.HasAppendedLog = true
				}
			}
			delta.ModifiedFiles = append(delta.ModifiedFiles, change)
		}
	}
	return delta, nil
}

func runThreeWayMergeFile(currentData, baseData, otherData []byte) (clean bool, merged []byte) {
	tempDir, err := os.MkdirTemp("", "prism-merge-*")
	if err != nil {
		return false, nil
	}
	defer os.RemoveAll(tempDir)

	currentPath := filepath.Join(tempDir, "current")
	basePath := filepath.Join(tempDir, "base")
	otherPath := filepath.Join(tempDir, "other")
	if err := os.WriteFile(currentPath, currentData, 0o600); err != nil {
		return false, nil
	}
	if err := os.WriteFile(basePath, baseData, 0o600); err != nil {
		return false, nil
	}
	if err := os.WriteFile(otherPath, otherData, 0o600); err != nil {
		return false, nil
	}

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", "merge-file", "-p", currentPath, basePath, otherPath)
	hideWindow(cmd)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return false, nil
	}
	return true, stdout.Bytes()
}

func appendLogLines(existingData []byte, newLines []string) []byte {
	if len(newLines) == 0 {
		return existingData
	}
	existingText := string(existingData)
	trimmedBlock := strings.Join(newLines, "\n")
	if strings.HasSuffix(existingText, trimmedBlock) || strings.HasSuffix(existingText, trimmedBlock+"\n") {
		return existingData
	}
	combined := existingText
	if combined != "" && !strings.HasSuffix(combined, "\n") {
		combined += "\n"
	}
	combined += trimmedBlock
	if !strings.HasSuffix(combined, "\n") {
		combined += "\n"
	}
	return []byte(combined)
}

func writeFileAtomicBytes(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := path + ".prism-tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

func sortedUniqueStrings(vals []string) []string {
	if len(vals) == 0 {
		return nil
	}
	seen := make(map[string]bool, len(vals))
	out := make([]string, 0, len(vals))
	for _, v := range vals {
		if v != "" && !seen[v] {
			seen[v] = true
			out = append(out, v)
		}
	}
	sort.Strings(out)
	return out
}

// MergeWorktreeDelta deterministically merges a WorktreeDelta into vaultPath using 3-way git merge-file,
// append-only log.md merging, optional hot.md gating, and atomic rollback on conflict or error.
func MergeWorktreeDelta(vaultPath string, delta WorktreeDelta, allowHotUpdate bool) (WorktreeMergeResult, error) {
	var appliedPaths []string
	var conflictedPaths []string
	var createdPaths []string
	var createdPathsRel []string
	backupData := map[string][]byte{}

	backupIfNeeded := func(absPath string) {
		if _, exists := backupData[absPath]; exists {
			return
		}
		if existing, err := os.ReadFile(absPath); err == nil {
			backupData[absPath] = existing
		}
	}

	rollback := func() {
		for i := len(createdPaths) - 1; i >= 0; i-- {
			_ = os.Remove(createdPaths[i])
		}
		for absPath, orig := range backupData {
			_ = writeFileAtomicBytes(absPath, orig)
		}
	}

	writeTracked := func(absPath string, data []byte, relPath string) error {
		if err := os.MkdirAll(filepath.Dir(absPath), 0o755); err != nil {
			return err
		}
		if _, err := os.Stat(absPath); err == nil {
			backupIfNeeded(absPath)
		} else {
			createdPaths = append(createdPaths, absPath)
			createdPathsRel = append(createdPathsRel, relPath)
		}
		if err := writeFileAtomicBytes(absPath, data); err != nil {
			return err
		}
		appliedPaths = append(appliedPaths, relPath)
		return nil
	}

	// Added files
	for _, change := range delta.AddedFiles {
		if !isSafeRelativeVaultPath(change.Path) || isRawGuardrailPath(change.Path) {
			continue
		}
		if change.Path == "20-Memory/hot.md" && !allowHotUpdate {
			continue
		}
		targetPath := filepath.Join(vaultPath, filepath.FromSlash(change.Path))
		currentData, err := os.ReadFile(targetPath)
		if errors.Is(err, os.ErrNotExist) {
			if werr := writeTracked(targetPath, change.Data, change.Path); werr != nil {
				rollback()
				return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: werr.Error()}, werr
			}
			continue
		}
		if err != nil {
			rollback()
			return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: err.Error()}, err
		}
		if bytes.Equal(currentData, change.Data) {
			continue
		}
		if clean, merged := runThreeWayMergeFile(currentData, nil, change.Data); clean {
			if werr := writeTracked(targetPath, merged, change.Path); werr != nil {
				rollback()
				return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: werr.Error()}, werr
			}
		} else {
			conflictedPaths = append(conflictedPaths, change.Path)
		}
	}

	// Modified files
	for _, change := range delta.ModifiedFiles {
		if !isSafeRelativeVaultPath(change.Path) || isRawGuardrailPath(change.Path) {
			continue
		}
		if change.Path == "20-Memory/hot.md" && !allowHotUpdate {
			continue
		}
		targetPath := filepath.Join(vaultPath, filepath.FromSlash(change.Path))

		// Rule B: log.md append-only deterministic merge
		if change.Path == "log.md" && change.HasAppendedLog {
			currentData, err := os.ReadFile(targetPath)
			if errors.Is(err, os.ErrNotExist) {
				if werr := writeTracked(targetPath, change.Data, change.Path); werr != nil {
					rollback()
					return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: werr.Error()}, werr
				}
				continue
			}
			if err != nil {
				rollback()
				return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: err.Error()}, err
			}
			updated := appendLogLines(currentData, change.AppendedLogLines)
			if !bytes.Equal(updated, currentData) {
				if werr := writeTracked(targetPath, updated, change.Path); werr != nil {
					rollback()
					return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: werr.Error()}, werr
				}
			}
			continue
		}

		currentData, err := os.ReadFile(targetPath)
		if errors.Is(err, os.ErrNotExist) {
			if werr := writeTracked(targetPath, change.Data, change.Path); werr != nil {
				rollback()
				return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: werr.Error()}, werr
			}
			continue
		}
		if err != nil {
			rollback()
			return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: err.Error()}, err
		}
		if bytes.Equal(currentData, change.Data) {
			continue
		}
		if change.HasBase && bytes.Equal(currentData, change.BaseData) {
			if werr := writeTracked(targetPath, change.Data, change.Path); werr != nil {
				rollback()
				return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: werr.Error()}, werr
			}
			continue
		}
		var baseForMerge []byte
		if change.HasBase {
			baseForMerge = change.BaseData
		}
		if clean, merged := runThreeWayMergeFile(currentData, baseForMerge, change.Data); clean {
			if werr := writeTracked(targetPath, merged, change.Path); werr != nil {
				rollback()
				return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: werr.Error()}, werr
			}
		} else {
			conflictedPaths = append(conflictedPaths, change.Path)
		}
	}

	// Deleted files
	for _, relPath := range delta.DeletedFiles {
		if !isSafeRelativeVaultPath(relPath) || isRawGuardrailPath(relPath) {
			continue
		}
		if relPath == "20-Memory/hot.md" && !allowHotUpdate {
			continue
		}
		targetPath := filepath.Join(vaultPath, filepath.FromSlash(relPath))
		currentData, err := os.ReadFile(targetPath)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			rollback()
			return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: err.Error()}, err
		}
		baseData, baseErr := RunGitRawData(vaultPath, "show", delta.BaseCommit+":"+relPath)
		if baseErr == nil && bytes.Equal(currentData, baseData) {
			backupIfNeeded(targetPath)
			if rerr := os.Remove(targetPath); rerr != nil {
				rollback()
				return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: rerr.Error()}, rerr
			}
			appliedPaths = append(appliedPaths, relPath)
		} else {
			conflictedPaths = append(conflictedPaths, relPath)
		}
	}

	// Renamed files
	for _, rename := range delta.RenamedFiles {
		if !isSafeRelativeVaultPath(rename.OldPath) || !isSafeRelativeVaultPath(rename.NewPath) ||
			isRawGuardrailPath(rename.OldPath) || isRawGuardrailPath(rename.NewPath) {
			continue
		}
		if (rename.OldPath == "20-Memory/hot.md" || rename.NewPath == "20-Memory/hot.md") && !allowHotUpdate {
			continue
		}
		oldPath := filepath.Join(vaultPath, filepath.FromSlash(rename.OldPath))
		newPath := filepath.Join(vaultPath, filepath.FromSlash(rename.NewPath))
		oldCurrent, oldErr := os.ReadFile(oldPath)
		_, newStatErr := os.Stat(newPath)
		oldMatchesBase := rename.HasBase && oldErr == nil && bytes.Equal(oldCurrent, rename.BaseData)
		if oldMatchesBase && errors.Is(newStatErr, os.ErrNotExist) {
			backupIfNeeded(oldPath)
			if rerr := os.Remove(oldPath); rerr != nil {
				rollback()
				return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: rerr.Error()}, rerr
			}
			if werr := writeTracked(newPath, rename.Data, rename.NewPath); werr != nil {
				rollback()
				return WorktreeMergeResult{Status: WorktreeMergeFailed, ErrorMessage: werr.Error()}, werr
			}
			appliedPaths = append(appliedPaths, rename.OldPath)
		} else {
			conflictedPaths = append(conflictedPaths, rename.NewPath)
		}
	}

	if len(conflictedPaths) > 0 {
		rollback()
		return WorktreeMergeResult{
			Status:        WorktreeMergeConflict,
			ConflictPaths: sortedUniqueStrings(conflictedPaths),
		}, nil
	}
	return WorktreeMergeResult{
		Status:       WorktreeMergeMerged,
		AppliedPaths: sortedUniqueStrings(appliedPaths),
		CreatedPaths: sortedUniqueStrings(createdPathsRel),
	}, nil
}
