// SPDX-License-Identifier: MIT
package memory

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"
	"unicode"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

const (
	vaultSkillsRelDir      = ".agents/skills"
	skillProvenanceFile    = ".prism-skill.json"
	maxWikiSkillContentLen = 24000
	gitCloneTimeout        = 30 * time.Second
)

// ParsedSkillSource holds normalized components of a Wiki Skill repository source.
type ParsedSkillSource struct {
	Raw           string
	CloneURL      string
	DisplaySource string
	Ref           string
	Subpath       string
	IsLocal       bool
	RepoName      string
}

type wikiSkillProvenance struct {
	Source     string `json:"source"`
	SkillName  string `json:"skill_name"`
	CommitHash string `json:"commit_hash"`
	IsCustom   bool   `json:"is_custom,omitempty"`
	SyncedAtMs int64  `json:"synced_at_ms"`
}

// VaultSkillsDir returns <vaultPath>/.agents/skills.
func VaultSkillsDir(vaultPath string) string {
	return filepath.Join(vaultPath, ".agents", "skills")
}

// IsValidSkillName rejects traversal sequences, separators, control chars, and leading dots.
func IsValidSkillName(name string) bool {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" || len(trimmed) > 128 {
		return false
	}
	if strings.HasPrefix(trimmed, ".") || strings.Contains(trimmed, "..") {
		return false
	}
	for _, r := range trimmed {
		if unicode.IsControl(r) {
			return false
		}
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|':
			return false
		}
	}
	return true
}

func expandHomePath(raw string) string {
	t := strings.TrimSpace(raw)
	if t == "" {
		return ""
	}
	if t == "~" || strings.HasPrefix(t, "~/") || strings.HasPrefix(t, `~\`) {
		if home, err := os.UserHomeDir(); err == nil && home != "" {
			if t == "~" {
				return home
			}
			return filepath.Join(home, t[2:])
		}
	}
	return t
}

// ParseSkillSource normalizes owner/repo, owner/repo@ref, GitHub URLs, tree URLs, file:// URLs, and local paths.
func ParseSkillSource(rawSource string) (ParsedSkillSource, error) {
	raw := strings.TrimSpace(rawSource)
	if raw == "" {
		raw = config.DefaultWikiSkillSource
	}
	if strings.HasPrefix(raw, "-") {
		return ParsedSkillSource{}, fmt.Errorf("invalid skill source: %s", raw)
	}

	lower := strings.ToLower(raw)
	if strings.HasPrefix(lower, "file://") {
		u, err := url.Parse(raw)
		if err != nil {
			return ParsedSkillSource{}, fmt.Errorf("invalid file URL: %w", err)
		}
		p := u.Path
		if len(p) >= 3 && p[0] == '/' && p[2] == ':' {
			p = p[1:]
		}
		return ParsedSkillSource{
			Raw:           raw,
			CloneURL:      raw,
			DisplaySource: filepath.FromSlash(p),
			IsLocal:       true,
			RepoName:      strings.TrimSuffix(filepath.Base(p), ".git"),
		}, nil
	}

	expanded := expandHomePath(raw)
	if filepath.IsAbs(expanded) || strings.HasPrefix(expanded, "./") || strings.HasPrefix(expanded, "../") || strings.HasPrefix(expanded, `.\`) || strings.HasPrefix(expanded, `..\`) {
		abs, err := filepath.Abs(expanded)
		if err != nil {
			abs = expanded
		}
		return ParsedSkillSource{
			Raw:           raw,
			CloneURL:      abs,
			DisplaySource: raw,
			IsLocal:       true,
			RepoName:      strings.TrimSuffix(filepath.Base(abs), ".git"),
		}, nil
	}

	if info, err := os.Stat(expanded); err == nil && info.IsDir() {
		abs, aerr := filepath.Abs(expanded)
		if aerr != nil {
			abs = expanded
		}
		return ParsedSkillSource{
			Raw:           raw,
			CloneURL:      abs,
			DisplaySource: raw,
			IsLocal:       true,
			RepoName:      strings.TrimSuffix(filepath.Base(abs), ".git"),
		}, nil
	}

	if strings.HasPrefix(lower, "https://") || strings.HasPrefix(lower, "http://") {
		u, err := url.Parse(raw)
		if err != nil || u.Host == "" {
			return ParsedSkillSource{}, fmt.Errorf("invalid repository URL: %s", raw)
		}
		parts := splitNonEmpty(u.Path, '/')
		if len(parts) >= 4 && parts[2] == "tree" {
			owner := parts[0]
			repo := strings.TrimSuffix(parts[1], ".git")
			ref := parts[3]
			subpath := strings.Join(parts[4:], "/")
			cloneURL := fmt.Sprintf("%s://%s/%s/%s.git", u.Scheme, u.Host, owner, repo)
			return ParsedSkillSource{
				Raw:           raw,
				CloneURL:      cloneURL,
				DisplaySource: owner + "/" + repo + "@" + ref,
				Ref:           ref,
				Subpath:       subpath,
				RepoName:      repo,
			}, nil
		}
		repoName := strings.TrimSuffix(filepath.Base(u.Path), ".git")
		cloneURL := raw
		display := raw
		if strings.EqualFold(u.Host, "github.com") && len(parts) == 2 {
			repoClean := strings.TrimSuffix(parts[1], ".git")
			display = parts[0] + "/" + repoClean
			if !strings.HasSuffix(cloneURL, ".git") {
				cloneURL += ".git"
			}
		}
		return ParsedSkillSource{
			Raw:           raw,
			CloneURL:      cloneURL,
			DisplaySource: display,
			RepoName:      repoName,
		}, nil
	}

	if strings.HasPrefix(raw, "git@") || strings.HasPrefix(lower, "ssh://") {
		return ParsedSkillSource{
			Raw:           raw,
			CloneURL:      raw,
			DisplaySource: raw,
			RepoName:      strings.TrimSuffix(filepath.Base(strings.ReplaceAll(raw, ":", "/")), ".git"),
		}, nil
	}

	slug := raw
	ref := ""
	if idx := strings.IndexByte(raw, '@'); idx >= 0 {
		slug = raw[:idx]
		ref = strings.TrimSpace(raw[idx+1:])
	}
	parts := splitNonEmpty(slug, '/')
	if len(parts) != 2 || strings.Contains(parts[0], "..") || strings.Contains(parts[1], "..") {
		return ParsedSkillSource{}, fmt.Errorf("invalid skill source (expected owner/repo, owner/repo@ref, URL, or local path): %s", raw)
	}
	owner := parts[0]
	repo := strings.TrimSuffix(parts[1], ".git")
	display := owner + "/" + repo
	if ref != "" {
		display += "@" + ref
	}
	return ParsedSkillSource{
		Raw:           raw,
		CloneURL:      fmt.Sprintf("https://github.com/%s/%s.git", owner, repo),
		DisplaySource: display,
		Ref:           ref,
		RepoName:      repo,
	}, nil
}

// ParseSkillFrontmatter extracts name and description from a SKILL.md YAML header.
func ParseSkillFrontmatter(markdown string) (name, description string) {
	norm := strings.ReplaceAll(strings.ReplaceAll(markdown, "\r\n", "\n"), "\r", "\n")
	if !strings.HasPrefix(norm, "---\n") {
		return "", ""
	}
	lines := strings.Split(norm, "\n")
	end := -1
	for i := 1; i < len(lines); i++ {
		t := strings.TrimSpace(lines[i])
		if t == "---" || t == "..." {
			end = i
			break
		}
	}
	if end < 0 {
		return "", ""
	}
	leadingIndent := func(s string) int {
		n := 0
		for _, r := range s {
			if r == ' ' {
				n++
			} else if r == '\t' {
				n += 2
			} else {
				break
			}
		}
		return n
	}
	isBlockScalar := func(v string) bool {
		if len(v) == 0 || (v[0] != '>' && v[0] != '|') {
			return false
		}
		for i := 1; i < len(v); i++ {
			c := v[i]
			if c != '-' && c != '+' && (c < '0' || c > '9') {
				return false
			}
		}
		return true
	}

	for i := 1; i < end; i++ {
		rawLine := lines[i]
		indent := leadingIndent(rawLine)
		line := strings.TrimSpace(rawLine)
		if line == "" || strings.HasPrefix(line, "#") || indent > 0 {
			continue
		}
		idx := strings.IndexByte(line, ':')
		if idx <= 0 {
			continue
		}
		k := strings.ToLower(strings.TrimSpace(line[:idx]))
		v := strings.TrimSpace(line[idx+1:])
		if isBlockScalar(v) {
			folded := v[0] == '>'
			var block []string
			j := i + 1
			for j < end {
				subRaw := lines[j]
				subTrim := strings.TrimSpace(subRaw)
				if subTrim == "" {
					block = append(block, "")
					j++
					continue
				}
				if leadingIndent(subRaw) <= indent {
					break
				}
				block = append(block, subTrim)
				j++
			}
			i = j - 1
			for len(block) > 0 && block[0] == "" {
				block = block[1:]
			}
			for len(block) > 0 && block[len(block)-1] == "" {
				block = block[:len(block)-1]
			}
			if folded {
				var paragraphs []string
				var cur []string
				for _, bl := range block {
					if bl == "" {
						if len(cur) > 0 {
							paragraphs = append(paragraphs, strings.Join(cur, " "))
							cur = nil
						}
					} else {
						cur = append(cur, bl)
					}
				}
				if len(cur) > 0 {
					paragraphs = append(paragraphs, strings.Join(cur, " "))
				}
				v = strings.Join(paragraphs, "\n")
			} else {
				v = strings.Join(block, "\n")
			}
			v = strings.TrimSpace(v)
		} else if len(v) >= 2 && ((v[0] == '"' && v[len(v)-1] == '"') || (v[0] == '\'' && v[len(v)-1] == '\'')) {
			v = v[1 : len(v)-1]
		}
		if k == "name" && name == "" {
			name = v
		} else if k == "description" && description == "" {
			description = v
		}
	}
	return name, description
}

// DiscoverRepoSkills clones (or reads locally) a skill repository and lists discovered SKILL.md entries.
func DiscoverRepoSkills(ctx context.Context, rawSource string) ([]WikiSkillSummary, error) {
	parsed, err := ParseSkillSource(rawSource)
	if err != nil {
		return nil, err
	}
	var out []WikiSkillSummary
	err = withPreparedSourceRoot(ctx, parsed, func(rootDir, commit string) error {
		out = scanSkillsInRepo(rootDir, parsed, commit)
		return nil
	})
	if err != nil {
		return nil, err
	}
	return out, nil
}

// SyncWikiSkill clones a source repository and installs the selected skill into <vault>/.agents/skills/<name>/.
func SyncWikiSkill(ctx context.Context, vaultPath, rawSource, requestedName string) (WikiSkillSummary, error) {
	if !VaultExists(vaultPath) {
		return WikiSkillSummary{}, fmt.Errorf("vault directory not found: %s", vaultPath)
	}
	parsed, err := ParseSkillSource(rawSource)
	if err != nil {
		return WikiSkillSummary{}, err
	}
	reqName := strings.TrimSpace(requestedName)

	var result WikiSkillSummary
	err = withPreparedSourceRoot(ctx, parsed, func(rootDir, commit string) error {
		discovered := scanSkillsInRepo(rootDir, parsed, commit)
		if len(discovered) == 0 {
			return fmt.Errorf("no SKILL.md found in %s", parsed.DisplaySource)
		}
		selected, serr := selectRepoSkill(discovered, reqName, parsed.Subpath, parsed.DisplaySource)
		if serr != nil {
			return serr
		}
		resolvedName := selected.Name
		if !IsValidSkillName(resolvedName) {
			if IsValidSkillName(reqName) {
				resolvedName = reqName
			} else {
				resolvedName = config.DefaultWikiSkillName
			}
		}
		if !IsValidSkillName(resolvedName) {
			return fmt.Errorf("invalid skill name: %s", resolvedName)
		}
		srcDir := filepath.Dir(selected.AbsolutePath)
		nowMs := time.Now().UnixMilli()
		prov := wikiSkillProvenance{
			Source:     parsed.DisplaySource,
			SkillName:  resolvedName,
			CommitHash: commit,
			IsCustom:   false,
			SyncedAtMs: nowMs,
		}
		destMD, ierr := installSkillDirAtomically(srcDir, vaultPath, resolvedName, prov)
		if ierr != nil {
			return ierr
		}
		result = WikiSkillSummary{
			Name:         resolvedName,
			Description:  selected.Description,
			RelativePath: filepath.ToSlash(filepath.Join(vaultSkillsRelDir, resolvedName, "SKILL.md")),
			AbsolutePath: destMD,
			Source:       parsed.DisplaySource,
			CommitHash:   commit,
			IsCustom:     false,
			UpdatedAtMs:  nowMs,
		}
		return nil
	})
	return result, err
}

// ImportCustomWikiSkill copies a local SKILL.md file or skill directory into <vault>/.agents/skills/<name>/.
func ImportCustomWikiSkill(vaultPath, rawLocalPath, preferredName string) (WikiSkillSummary, error) {
	if !VaultExists(vaultPath) {
		return WikiSkillSummary{}, fmt.Errorf("vault directory not found: %s", vaultPath)
	}
	localPath := resolveLocalSkillPath(rawLocalPath, vaultPath)
	info, err := os.Stat(localPath)
	if err != nil {
		return WikiSkillSummary{}, fmt.Errorf("custom skill path not found: %s", localPath)
	}
	nowMs := time.Now().UnixMilli()
	sourceLabel := "custom:" + localPath

	if info.IsDir() {
		skillMD := filepath.Join(localPath, "SKILL.md")
		data, rerr := os.ReadFile(skillMD)
		if rerr != nil {
			return WikiSkillSummary{}, fmt.Errorf("SKILL.md not found in directory: %s", localPath)
		}
		name, desc := ParseSkillFrontmatter(string(data))
		cand := strings.TrimSpace(preferredName)
		if cand == "" {
			if name != "" {
				cand = name
			} else {
				cand = filepath.Base(localPath)
			}
		}
		resolved := sanitizeSkillName(cand)
		prov := wikiSkillProvenance{
			Source:     sourceLabel,
			SkillName:  resolved,
			IsCustom:   true,
			SyncedAtMs: nowMs,
		}
		destMD, ierr := installSkillDirAtomically(localPath, vaultPath, resolved, prov)
		if ierr != nil {
			return WikiSkillSummary{}, ierr
		}
		return WikiSkillSummary{
			Name:         resolved,
			Description:  desc,
			RelativePath: filepath.ToSlash(filepath.Join(vaultSkillsRelDir, resolved, "SKILL.md")),
			AbsolutePath: destMD,
			Source:       sourceLabel,
			IsCustom:     true,
			UpdatedAtMs:  nowMs,
		}, nil
	}

	data, err := os.ReadFile(localPath)
	if err != nil {
		return WikiSkillSummary{}, err
	}
	name, desc := ParseSkillFrontmatter(string(data))
	cand := strings.TrimSpace(preferredName)
	if cand == "" {
		if name != "" {
			cand = name
		} else {
			stem := strings.TrimSuffix(filepath.Base(localPath), filepath.Ext(localPath))
			if stem != "" && !strings.EqualFold(stem, "SKILL") {
				cand = stem
			} else {
				cand = "custom-wiki-skill"
			}
		}
	}
	resolved := sanitizeSkillName(cand)
	tmpDir, err := os.MkdirTemp("", "prism-custom-skill-*")
	if err != nil {
		return WikiSkillSummary{}, err
	}
	defer os.RemoveAll(tmpDir)
	if err := os.WriteFile(filepath.Join(tmpDir, "SKILL.md"), data, 0o644); err != nil {
		return WikiSkillSummary{}, err
	}
	prov := wikiSkillProvenance{
		Source:     sourceLabel,
		SkillName:  resolved,
		IsCustom:   true,
		SyncedAtMs: nowMs,
	}
	destMD, err := installSkillDirAtomically(tmpDir, vaultPath, resolved, prov)
	if err != nil {
		return WikiSkillSummary{}, err
	}
	return WikiSkillSummary{
		Name:         resolved,
		Description:  desc,
		RelativePath: filepath.ToSlash(filepath.Join(vaultSkillsRelDir, resolved, "SKILL.md")),
		AbsolutePath: destMD,
		Source:       sourceLabel,
		IsCustom:     true,
		UpdatedAtMs:  nowMs,
	}, nil
}

// ListVaultSkills enumerates project-scoped skills inside <vault>/.agents/skills/.
func ListVaultSkills(vaultPath string) []WikiSkillSummary {
	dir := VaultSkillsDir(vaultPath)
	entries, err := os.ReadDir(dir)
	if err != nil {
		return []WikiSkillSummary{}
	}
	out := make([]WikiSkillSummary, 0, len(entries))
	for _, e := range entries {
		folder := e.Name()
		if !e.IsDir() || strings.HasPrefix(folder, ".") {
			continue
		}
		skillDir := filepath.Join(dir, folder)
		skillMD := filepath.Join(skillDir, "SKILL.md")
		data, rerr := os.ReadFile(skillMD)
		if rerr != nil {
			continue
		}
		name, desc := ParseSkillFrontmatter(string(data))
		if name == "" {
			name = folder
		}
		prov := readSkillProvenance(skillDir)
		updatedMs := prov.SyncedAtMs
		if updatedMs == 0 {
			if info, serr := os.Stat(skillMD); serr == nil {
				updatedMs = info.ModTime().UnixMilli()
			}
		}
		out = append(out, WikiSkillSummary{
			Name:         name,
			Description:  desc,
			RelativePath: filepath.ToSlash(filepath.Join(vaultSkillsRelDir, folder, "SKILL.md")),
			AbsolutePath: skillMD,
			Source:       prov.Source,
			CommitHash:   prov.CommitHash,
			IsCustom:     prov.IsCustom || strings.HasPrefix(prov.Source, "custom:"),
			UpdatedAtMs:  updatedMs,
		})
	}
	sort.Slice(out, func(i, j int) bool {
		return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name)
	})
	return out
}

// GetWikiSkillStatus computes the current project-scoped Wiki Skill status for a Vault and config.
func GetWikiSkillStatus(vaultPath string, cfg Config) WikiSkillStatus {
	src := strings.TrimSpace(cfg.WikiSkillSource)
	if src == "" {
		src = config.DefaultWikiSkillSource
	}
	name := strings.TrimSpace(cfg.WikiSkillName)
	custom := strings.TrimSpace(cfg.WikiSkillCustomPath)
	if !VaultExists(vaultPath) {
		return WikiSkillStatus{
			VaultConfigured:  false,
			Installed:        false,
			VaultSkills:      []WikiSkillSummary{},
			ConfiguredSource: src,
			ConfiguredName:   name,
			CustomPath:       custom,
		}
	}
	skills := ListVaultSkills(vaultPath)
	active, errMsg := resolveActiveWikiSkillWithErr(vaultPath, cfg, skills)
	return WikiSkillStatus{
		VaultConfigured:  true,
		Installed:        active != nil,
		ActiveSkill:      active,
		VaultSkills:      skills,
		ConfiguredSource: src,
		ConfiguredName:   name,
		CustomPath:       custom,
		ErrorMessage:     errMsg,
	}
}

// ResolveActiveWikiSkill returns the active project-scoped or custom Wiki Skill, if any.
func ResolveActiveWikiSkill(vaultPath string, cfg Config) *WikiSkillSummary {
	active, _ := resolveActiveWikiSkillWithErr(vaultPath, cfg, ListVaultSkills(vaultPath))
	return active
}

func resolveActiveWikiSkillWithErr(vaultPath string, cfg Config, vaultSkills []WikiSkillSummary) (*WikiSkillSummary, string) {
	customRaw := strings.TrimSpace(cfg.WikiSkillCustomPath)
	if customRaw != "" {
		resolved := resolveLocalSkillPath(customRaw, vaultPath)
		info, err := os.Stat(resolved)
		if err != nil {
			return nil, fmt.Sprintf("自定义 Wiki Skill 路径不存在：%s", customRaw)
		}
		skillFile := resolved
		if info.IsDir() {
			skillFile = filepath.Join(resolved, "SKILL.md")
			if _, serr := os.Stat(skillFile); serr != nil {
				return nil, fmt.Sprintf("自定义目录中未找到 SKILL.md：%s", customRaw)
			}
		}
		data, _ := os.ReadFile(skillFile)
		name, desc := ParseSkillFrontmatter(string(data))
		if name == "" {
			if info.IsDir() {
				name = filepath.Base(resolved)
			} else {
				stem := strings.TrimSuffix(filepath.Base(resolved), filepath.Ext(resolved))
				if strings.EqualFold(stem, "SKILL") || stem == "" {
					name = "custom-wiki-skill"
				} else {
					name = stem
				}
			}
		}
		var mtime int64
		if fi, serr := os.Stat(skillFile); serr == nil {
			mtime = fi.ModTime().UnixMilli()
		}
		rel := customRaw
		if r, rerr := filepath.Rel(vaultPath, skillFile); rerr == nil && !strings.HasPrefix(r, "..") {
			rel = filepath.ToSlash(r)
		}
		s := WikiSkillSummary{
			Name:         name,
			Description:  desc,
			RelativePath: rel,
			AbsolutePath: skillFile,
			Source:       "custom",
			IsCustom:     true,
			UpdatedAtMs:  mtime,
		}
		return &s, ""
	}

	reqName := strings.TrimSpace(cfg.WikiSkillName)
	if reqName != "" {
		low := strings.ToLower(reqName)
		for i := range vaultSkills {
			folder := strings.ToLower(filepath.Base(filepath.Dir(vaultSkills[i].AbsolutePath)))
			if strings.ToLower(vaultSkills[i].Name) == low || folder == low {
				cp := vaultSkills[i]
				return &cp, ""
			}
		}
		if low == "ai-memory-wiki" {
			defLow := strings.ToLower(config.DefaultWikiSkillName)
			for i := range vaultSkills {
				folder := strings.ToLower(filepath.Base(filepath.Dir(vaultSkills[i].AbsolutePath)))
				if strings.ToLower(vaultSkills[i].Name) == defLow || folder == defLow {
					cp := vaultSkills[i]
					return &cp, ""
				}
			}
		}
		return nil, ""
	}

	for i := range vaultSkills {
		n := strings.ToLower(vaultSkills[i].Name)
		if strings.Contains(n, "wiki") || strings.Contains(n, "memory") {
			cp := vaultSkills[i]
			return &cp, ""
		}
	}
	if len(vaultSkills) > 0 {
		cp := vaultSkills[0]
		return &cp, ""
	}
	return nil, ""
}

// ReadSkillContent reads SKILL.md and truncates at maxChars (default 24,000).
func ReadSkillContent(skill *WikiSkillSummary, maxChars int) string {
	if skill == nil || strings.TrimSpace(skill.AbsolutePath) == "" {
		return ""
	}
	if maxChars <= 0 {
		maxChars = maxWikiSkillContentLen
	}
	data, err := os.ReadFile(skill.AbsolutePath)
	if err != nil {
		return ""
	}
	text := string(data)
	runes := []rune(text)
	if len(runes) <= maxChars {
		return text
	}
	return string(runes[:maxChars]) + fmt.Sprintf("\n\n... [truncated at %d chars; full file at %s]", maxChars, skill.AbsolutePath)
}

func resolveLocalSkillPath(raw, vaultPath string) string {
	expanded := expandHomePath(raw)
	if filepath.IsAbs(expanded) {
		return filepath.Clean(expanded)
	}
	return filepath.Clean(filepath.Join(vaultPath, expanded))
}

func sanitizeSkillName(raw string) string {
	t := strings.TrimSpace(raw)
	if IsValidSkillName(t) {
		return t
	}
	var b strings.Builder
	for _, r := range t {
		if unicode.IsControl(r) || strings.ContainsRune(`/\:*?"<>|`, r) {
			b.WriteByte('-')
			continue
		}
		b.WriteRune(r)
	}
	s := strings.TrimLeft(b.String(), ".")
	s = strings.ReplaceAll(s, "..", "-")
	s = strings.Trim(s, " -_")
	if s == "" {
		return "custom-wiki-skill"
	}
	if r := []rune(s); len(r) > 64 {
		return string(r[:64])
	}
	return s
}

func withPreparedSourceRoot(ctx context.Context, parsed ParsedSkillSource, fn func(rootDir, commit string) error) error {
	if parsed.IsLocal {
		localDir := parsed.CloneURL
		if strings.HasPrefix(strings.ToLower(localDir), "file://") {
			localDir = parsed.DisplaySource
		}
		info, err := os.Stat(localDir)
		if err != nil || !info.IsDir() {
			return fmt.Errorf("local repository not found: %s", localDir)
		}
		_, gitErr := os.Stat(filepath.Join(localDir, ".git"))
		hasGit := gitErr == nil
		if hasGit && parsed.Ref != "" {
			tmpDir, err := os.MkdirTemp("", "prism-skill-repo-*")
			if err != nil {
				return err
			}
			defer os.RemoveAll(tmpDir)
			if err := cloneSkillRepo(ctx, parsed, tmpDir); err != nil {
				return err
			}
			return fn(tmpDir, readGitShortHead(ctx, tmpDir))
		}
		commit := ""
		if hasGit {
			commit = readGitShortHead(ctx, localDir)
		}
		return fn(localDir, commit)
	}

	tmpDir, err := os.MkdirTemp("", "prism-skill-repo-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmpDir)
	if err := cloneSkillRepo(ctx, parsed, tmpDir); err != nil {
		return err
	}
	return fn(tmpDir, readGitShortHead(ctx, tmpDir))
}

func cloneSkillRepo(ctx context.Context, parsed ParsedSkillSource, destDir string) error {
	args := []string{"clone", "--depth", "1"}
	if parsed.Ref != "" {
		if strings.HasPrefix(parsed.Ref, "-") {
			return fmt.Errorf("invalid ref: %s", parsed.Ref)
		}
		args = append(args, "--branch", parsed.Ref)
	}
	args = append(args, "--", parsed.CloneURL, destDir)

	cctx, cancel := context.WithTimeout(ctx, gitCloneTimeout)
	defer cancel()
	cmd := exec.CommandContext(cctx, "git", args...)
	cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0")
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		if errors.Is(cctx.Err(), context.DeadlineExceeded) {
			return fmt.Errorf("git clone timed out (%s): %s", gitCloneTimeout, parsed.DisplaySource)
		}
		detail := strings.TrimSpace(stderr.String())
		if detail == "" {
			detail = err.Error()
		}
		return fmt.Errorf("git clone %s failed: %s", parsed.DisplaySource, detail)
	}
	return nil
}

func readGitShortHead(ctx context.Context, repoDir string) string {
	cctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(cctx, "git", "-C", repoDir, "rev-parse", "--short", "HEAD")
	cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0")
	out, err := cmd.Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}

func scanSkillsInRepo(rootDir string, parsed ParsedSkillSource, commit string) []WikiSkillSummary {
	found := []WikiSkillSummary{}
	seen := map[string]bool{}
	skip := map[string]bool{".git": true, ".agents": true, ".github": true, "node_modules": true}

	consider := func(dir, relPrefix string) {
		abs, err := filepath.Abs(dir)
		if err != nil || seen[abs] {
			return
		}
		skillMD := filepath.Join(dir, "SKILL.md")
		info, serr := os.Stat(skillMD)
		if serr != nil || info.IsDir() {
			return
		}
		seen[abs] = true
		data, _ := os.ReadFile(skillMD)
		name, desc := ParseSkillFrontmatter(string(data))
		if name == "" {
			if relPrefix == "" {
				if parsed.RepoName != "" {
					name = parsed.RepoName
				} else {
					name = config.DefaultWikiSkillName
				}
			} else {
				name = filepath.Base(dir)
			}
		}
		rel := "SKILL.md"
		if relPrefix != "" {
			rel = filepath.ToSlash(filepath.Join(relPrefix, "SKILL.md"))
		}
		found = append(found, WikiSkillSummary{
			Name:         name,
			Description:  desc,
			RelativePath: rel,
			AbsolutePath: skillMD,
			Source:       parsed.DisplaySource,
			CommitHash:   commit,
		})
	}

	// 1. <root>/skills/<dir>/SKILL.md
	skillsRoot := filepath.Join(rootDir, "skills")
	if entries, err := os.ReadDir(skillsRoot); err == nil {
		for _, e := range entries {
			if e.IsDir() && !strings.HasPrefix(e.Name(), ".") && !skip[e.Name()] {
				consider(filepath.Join(skillsRoot, e.Name()), "skills/"+e.Name())
			}
		}
	}
	// 2. <root>/<dir>/SKILL.md
	if entries, err := os.ReadDir(rootDir); err == nil {
		for _, e := range entries {
			if e.IsDir() && !strings.HasPrefix(e.Name(), ".") && !skip[e.Name()] && e.Name() != "skills" {
				consider(filepath.Join(rootDir, e.Name()), e.Name())
			}
		}
	}
	// 3. <root>/SKILL.md
	consider(rootDir, "")

	sort.Slice(found, func(i, j int) bool {
		return strings.ToLower(found[i].Name) < strings.ToLower(found[j].Name)
	})
	return found
}

func selectRepoSkill(discovered []WikiSkillSummary, reqName, subpath, displaySource string) (WikiSkillSummary, error) {
	cleanSub := strings.Trim(subpath, "/")
	if cleanSub != "" {
		wantMD := cleanSub + "/SKILL.md"
		for _, item := range discovered {
			if item.RelativePath == wantMD || item.RelativePath == cleanSub {
				return item, nil
			}
		}
	}
	if reqName != "" {
		low := strings.ToLower(reqName)
		for _, item := range discovered {
			folder := strings.ToLower(filepath.Base(filepath.Dir(item.AbsolutePath)))
			if strings.ToLower(item.Name) == low || folder == low {
				return item, nil
			}
		}
		if low == "ai-memory-wiki" {
			defLow := strings.ToLower(config.DefaultWikiSkillName)
			for _, item := range discovered {
				folder := strings.ToLower(filepath.Base(filepath.Dir(item.AbsolutePath)))
				if strings.ToLower(item.Name) == defLow || folder == defLow {
					return item, nil
				}
			}
			for _, item := range discovered {
				n := strings.ToLower(item.Name)
				if strings.Contains(n, "wiki") || strings.Contains(n, "memory") {
					return item, nil
				}
			}
		}
		return WikiSkillSummary{}, fmt.Errorf("skill %q not found in %s; discovered: %s", reqName, displaySource, strings.Join(skillNames(discovered), ", "))
	}
	if len(discovered) == 1 {
		return discovered[0], nil
	}
	for _, item := range discovered {
		n := strings.ToLower(item.Name)
		if strings.Contains(n, "wiki") || strings.Contains(n, "memory") {
			return item, nil
		}
	}
	return WikiSkillSummary{}, fmt.Errorf("multiple skills found in %s, please specify skill name: %s", displaySource, strings.Join(skillNames(discovered), ", "))
}

func skillNames(items []WikiSkillSummary) []string {
	out := make([]string, len(items))
	for i, it := range items {
		out[i] = it.Name
	}
	return out
}

func installSkillDirAtomically(srcDir, vaultPath, skillName string, prov wikiSkillProvenance) (string, error) {
	skillsRoot := VaultSkillsDir(vaultPath)
	if err := os.MkdirAll(skillsRoot, 0o755); err != nil {
		return "", err
	}
	token := make([]byte, 6)
	_, _ = rand.Read(token)
	staging := filepath.Join(skillsRoot, ".staging-"+hex.EncodeToString(token))
	target := filepath.Join(skillsRoot, skillName)
	if err := os.MkdirAll(staging, 0o755); err != nil {
		return "", err
	}
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.RemoveAll(staging)
		}
	}()
	if err := copyDirSafely(srcDir, staging, srcDir); err != nil {
		return "", err
	}
	provData, err := json.MarshalIndent(prov, "", "  ")
	if err != nil {
		return "", err
	}
	provData = append(provData, '\n')
	if err := os.WriteFile(filepath.Join(staging, skillProvenanceFile), provData, 0o644); err != nil {
		return "", err
	}
	_ = os.RemoveAll(target)
	if err := os.Rename(staging, target); err != nil {
		return "", err
	}
	cleanup = false
	return filepath.Join(target, "SKILL.md"), nil
}

func copyDirSafely(srcDir, dstDir, rootDir string) error {
	realRoot, err := filepath.EvalSymlinks(rootDir)
	if err != nil {
		realRoot, _ = filepath.Abs(rootDir)
	}
	entries, err := os.ReadDir(srcDir)
	if err != nil {
		return err
	}
	for _, e := range entries {
		name := e.Name()
		if name == ".git" || name == ".DS_Store" || name == skillProvenanceFile {
			continue
		}
		srcPath := filepath.Join(srcDir, name)
		dstPath := filepath.Join(dstDir, name)
		linfo, lerr := os.Lstat(srcPath)
		if lerr != nil {
			return lerr
		}
		if linfo.Mode()&os.ModeSymlink != 0 {
			resolved, rerr := filepath.EvalSymlinks(srcPath)
			if rerr != nil {
				return fmt.Errorf("invalid symlink %s: %w", name, rerr)
			}
			if resolved != realRoot && !strings.HasPrefix(resolved, realRoot+string(os.PathSeparator)) {
				return fmt.Errorf("refusing symlink escaping source directory: %s", name)
			}
			linfo, lerr = os.Stat(resolved)
			if lerr != nil {
				return lerr
			}
			srcPath = resolved
		}
		if linfo.IsDir() {
			if err := os.MkdirAll(dstPath, 0o755); err != nil {
				return err
			}
			if err := copyDirSafely(srcPath, dstPath, rootDir); err != nil {
				return err
			}
			continue
		}
		if err := copySingleFile(srcPath, dstPath, linfo.Mode().Perm()); err != nil {
			return err
		}
	}
	return nil
}

func copySingleFile(src, dst string, perm os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, perm)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}

func readSkillProvenance(skillDir string) wikiSkillProvenance {
	data, err := os.ReadFile(filepath.Join(skillDir, skillProvenanceFile))
	if err != nil {
		return wikiSkillProvenance{}
	}
	var prov wikiSkillProvenance
	_ = json.Unmarshal(data, &prov)
	return prov
}

func splitNonEmpty(s string, sep byte) []string {
	raw := strings.Split(s, string(sep))
	out := make([]string, 0, len(raw))
	for _, p := range raw {
		t := strings.TrimSpace(p)
		if t != "" {
			out = append(out, t)
		}
	}
	return out
}
