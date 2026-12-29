// SPDX-License-Identifier: MIT
package adapters

import (
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type cacheEntry struct {
	modTimeUnixNano int64
	size            int64
	sessions        []protocol.CanonicalSession
}

// Scanner scans local AI coding tool session stores incrementally using an mtime+size cache.
type Scanner struct {
	HomeDir       string
	Tools         map[string]bool // nil/empty = all tools
	Days          int             // 0 = all time
	DedupEnabled  bool
	RedactSecrets bool
	CustomAider   []string
	CustomDirs    []string
	ExcludedPaths []string
	mu            sync.Mutex
	fileCache     map[string]cacheEntry
	lastScanCount int
}

// NewScanner returns a Scanner rooted at homeDir (or os.UserHomeDir if empty).
func NewScanner(homeDir string) *Scanner {
	if strings.TrimSpace(homeDir) == "" {
		if h, err := os.UserHomeDir(); err == nil {
			homeDir = h
		}
	}
	return &Scanner{
		HomeDir:       homeDir,
		DedupEnabled:  true,
		RedactSecrets: true,
		fileCache:     make(map[string]cacheEntry),
	}
}

// ClearCache drops the incremental mtime+size cache so the next Scan rereads all files.
func (s *Scanner) ClearCache() {
	s.mu.Lock()
	clear(s.fileCache)
	s.mu.Unlock()
}

// ApplyConfig updates scanner filters from a NodeConfig and clears cache when
// redaction/dedup/path settings change.
func (s *Scanner) ApplyConfig(cfg *config.NodeConfig) {
	if cfg == nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	tools := make(map[string]bool, len(cfg.EnabledTools))
	for _, t := range cfg.EnabledTools {
		tools[strings.ToLower(strings.TrimSpace(t))] = true
	}
	s.Tools = tools
	s.DedupEnabled = cfg.DedupEnabled
	s.RedactSecrets = cfg.RedactSecrets
	s.CustomDirs = append([]string{}, cfg.CustomDirs...)
	s.ExcludedPaths = append([]string{}, cfg.ExcludedPaths...)
	clear(s.fileCache)
}

// ListSessions implements protocol.SessionProvider.
func (s *Scanner) ListSessions(id *protocol.NodeIdentity) ([]protocol.CanonicalSession, error) {
	return s.Scan(id), nil
}

// Scan scans all enabled tool directories and returns deduplicated canonical sessions.
func (s *Scanner) Scan(id *protocol.NodeIdentity) []protocol.CanonicalSession {
	s.mu.Lock()
	defer s.mu.Unlock()

	var cutoffMs int64
	if s.Days > 0 {
		cutoffMs = time.Now().UnixMilli() - int64(s.Days)*86_400_000
	}

	seenPaths := make(map[string]bool)
	var collected []protocol.CanonicalSession
	redact := s.RedactSecrets

	addFromFile := func(path, tool string, parse func(string, string, *protocol.NodeIdentity, os.FileInfo, bool) ([]protocol.CanonicalSession, error)) {
		info, err := os.Stat(path)
		if err != nil || info.IsDir() || info.Size() == 0 {
			return
		}
		seenPaths[path] = true
		if cached, ok := s.fileCache[path]; ok && cached.modTimeUnixNano == info.ModTime().UnixNano() && cached.size == info.Size() {
			collected = append(collected, cached.sessions...)
			return
		}
		parsed, err := parse(path, tool, id, info, redact)
		if err != nil {
			return
		}
		s.fileCache[path] = cacheEntry{
			modTimeUnixNano: info.ModTime().UnixNano(),
			size:            info.Size(),
			sessions:        parsed,
		}
		collected = append(collected, parsed...)
	}

	wrapSingle := func(fn func(string, string, *protocol.NodeIdentity, os.FileInfo, bool) (*protocol.CanonicalSession, error)) func(string, string, *protocol.NodeIdentity, os.FileInfo, bool) ([]protocol.CanonicalSession, error) {
		return func(p, tool string, id *protocol.NodeIdentity, info os.FileInfo, r bool) ([]protocol.CanonicalSession, error) {
			one, err := fn(p, tool, id, info, r)
			if err != nil || one == nil {
				return nil, err
			}
			return []protocol.CanonicalSession{*one}, nil
		}
	}

	// JSONL & JSON based tools.
	if s.enabled(protocol.ToolAntigravity) {
		pattern := filepath.Join(s.HomeDir, ".gemini", "antigravity", "brain", "*", ".system_generated", "logs", "transcript.jsonl")
		for _, p := range safeGlob(pattern) {
			addFromFile(p, protocol.ToolAntigravity, wrapSingle(parseJSONLFile))
		}
	}
	if s.enabled(protocol.ToolClaude) {
		for _, p := range walkByExt(filepath.Join(s.HomeDir, ".claude", "projects"), ".jsonl") {
			addFromFile(p, protocol.ToolClaude, wrapSingle(parseJSONLFile))
		}
	}
	if s.enabled(protocol.ToolCodex) {
		for _, root := range []string{
			filepath.Join(s.HomeDir, ".codex", "sessions"),
			filepath.Join(s.HomeDir, ".codex", "archived_sessions"),
		} {
			for _, p := range walkByExt(root, ".jsonl") {
				addFromFile(p, protocol.ToolCodex, wrapSingle(parseJSONLFile))
			}
		}
	}
	if s.enabled(protocol.ToolGemini) {
		pattern := filepath.Join(s.HomeDir, ".gemini", "tmp", "*", "chats", "session-*.json")
		for _, p := range safeGlob(pattern) {
			addFromFile(p, protocol.ToolGemini, wrapSingle(parseJSONSessionFile))
		}
	}
	if s.enabled(protocol.ToolOpenCode) {
		for _, root := range s.openCodeRoots() {
			for _, p := range walkByExt(root, ".json", ".jsonl") {
				if strings.HasSuffix(p, ".jsonl") {
					addFromFile(p, protocol.ToolOpenCode, wrapSingle(parseJSONLFile))
				} else {
					addFromFile(p, protocol.ToolOpenCode, wrapSingle(parseJSONSessionFile))
				}
			}
		}
	}
	if s.enabled(protocol.ToolPi) {
		for _, p := range walkByExt(filepath.Join(s.HomeDir, ".pi", "agent", "sessions"), ".jsonl") {
			addFromFile(p, protocol.ToolPi, wrapSingle(parseJSONLFile))
		}
	}
	if s.enabled(protocol.ToolAmp) {
		for _, root := range s.ampRoots() {
			for _, p := range walkByExt(root, ".json", ".jsonl") {
				if strings.HasSuffix(p, ".jsonl") {
					addFromFile(p, protocol.ToolAmp, wrapSingle(parseJSONLFile))
				} else {
					addFromFile(p, protocol.ToolAmp, wrapSingle(parseJSONSessionFile))
				}
			}
		}
	}
	if s.enabled(protocol.ToolHermes) {
		for _, p := range walkByExt(filepath.Join(s.HomeDir, ".hermes", "sessions"), ".jsonl", ".json") {
			if strings.HasSuffix(p, ".jsonl") {
				addFromFile(p, protocol.ToolHermes, wrapSingle(parseJSONLFile))
			} else {
				addFromFile(p, protocol.ToolHermes, wrapSingle(parseJSONSessionFile))
			}
		}
	}
	if s.enabled(protocol.ToolAider) {
		aiderRoots := append([]string{s.HomeDir}, s.CustomAider...)
		aiderRoots = append(aiderRoots, s.CustomDirs...)
		for _, root := range uniquePaths(aiderRoots...) {
			for _, name := range []string{".aider.chat.history.md", ".aider.chat.history.jsonl"} {
				p := filepath.Join(root, name)
				if strings.HasSuffix(p, ".jsonl") {
					addFromFile(p, protocol.ToolAider, wrapSingle(parseJSONLFile))
				} else {
					addFromFile(p, protocol.ToolAider, func(fp, tool string, nid *protocol.NodeIdentity, fi os.FileInfo, r bool) ([]protocol.CanonicalSession, error) {
						one, err := parseAiderMarkdown(fp, nid, fi, r)
						if err != nil || one == nil {
							return nil, err
						}
						return []protocol.CanonicalSession{*one}, nil
					})
				}
			}
		}
	}
	// Custom directories (non-Aider JSON/JSONL/MD files)
	for _, root := range uniquePaths(s.CustomDirs...) {
		for _, p := range walkByExt(root, ".json", ".jsonl") {
			base := filepath.Base(p)
			if strings.HasPrefix(base, ".aider.") {
				continue
			}
			if strings.HasSuffix(p, ".jsonl") {
				addFromFile(p, protocol.ToolCustom, wrapSingle(parseJSONLFile))
			} else {
				addFromFile(p, protocol.ToolCustom, wrapSingle(parseJSONSessionFile))
			}
		}
	}

	// SQLite-backed tools.
	if s.enabled(protocol.ToolT3Code) {
		for _, p := range s.t3CodeDBs() {
			addFromFile(p, protocol.ToolT3Code, parseSQLiteOrchestratorDB)
		}
	}
	if s.enabled(protocol.ToolAlma) {
		for _, root := range s.almaRoots() {
			for _, p := range walkByExt(root, ".sqlite", ".db", ".sqlite3") {
				addFromFile(p, protocol.ToolAlma, parseSQLiteOrchestratorDB)
			}
			for _, p := range walkByExt(root, ".jsonl") {
				addFromFile(p, protocol.ToolAlma, wrapSingle(parseJSONLFile))
			}
		}
	}
	if s.enabled(protocol.ToolCursor) {
		for _, p := range s.vsCodeStateDBs("Cursor") {
			addFromFile(p, protocol.ToolCursor, parseVSCodeStateDB)
		}
	}
	if s.enabled(protocol.ToolWindsurf) {
		for _, p := range s.vsCodeStateDBs("Windsurf") {
			addFromFile(p, protocol.ToolWindsurf, parseVSCodeStateDB)
		}
	}

	// Prune deleted files from cache.
	for cachedPath := range s.fileCache {
		if !seenPaths[cachedPath] {
			delete(s.fileCache, cachedPath)
		}
	}

	if s.DedupEnabled {
		collected = DeduplicateOrchestrators(collected)
	}

	excludedNorm := make([]string, 0, len(s.ExcludedPaths))
	for _, p := range s.ExcludedPaths {
		if n := normalizeProjectPath(p); n != "" {
			excludedNorm = append(excludedNorm, n)
		}
	}

	out := make([]protocol.CanonicalSession, 0, len(collected))
	for _, sess := range collected {
		if cutoffMs > 0 && sess.UpdatedAtMs < cutoffMs {
			continue
		}
		if len(excludedNorm) > 0 && sess.ProjectPath != "" {
			normProj := normalizeProjectPath(sess.ProjectPath)
			skip := false
			for _, pre := range excludedNorm {
				if normProj == pre || strings.HasPrefix(normProj, pre+"/") {
					skip = true
					break
				}
			}
			if skip {
				continue
			}
		}
		sess.NormalizeSlices()
		out = append(out, sess)
	}
	s.lastScanCount = len(out)
	return out
}

func (s *Scanner) enabled(tool string) bool {
	if len(s.Tools) == 0 {
		return true
	}
	return s.Tools[tool]
}

func (s *Scanner) appDataDir() string {
	if v := os.Getenv("APPDATA"); v != "" && runtime.GOOS == "windows" {
		return v
	}
	switch runtime.GOOS {
	case "darwin":
		return filepath.Join(s.HomeDir, "Library", "Application Support")
	case "windows":
		return filepath.Join(s.HomeDir, "AppData", "Roaming")
	default:
		return filepath.Join(s.HomeDir, ".config")
	}
}

func (s *Scanner) localDataDir() string {
	if v := os.Getenv("LOCALAPPDATA"); v != "" && runtime.GOOS == "windows" {
		return v
	}
	switch runtime.GOOS {
	case "windows":
		return filepath.Join(s.HomeDir, "AppData", "Local")
	default:
		return filepath.Join(s.HomeDir, ".local", "share")
	}
}

func (s *Scanner) openCodeRoots() []string {
	return uniquePaths(
		filepath.Join(s.HomeDir, ".local", "share", "opencode", "storage"),
		filepath.Join(s.localDataDir(), "opencode", "storage"),
		filepath.Join(s.appDataDir(), "opencode", "storage"),
	)
}

func (s *Scanner) ampRoots() []string {
	return uniquePaths(
		filepath.Join(s.HomeDir, ".local", "share", "amp", "threads"),
		filepath.Join(s.localDataDir(), "amp", "threads"),
		filepath.Join(s.appDataDir(), "amp", "threads"),
	)
}

func (s *Scanner) t3CodeDBs() []string {
	candidates := uniquePaths(
		filepath.Join(s.HomeDir, ".t3", "userdata", "statev2.sqlite"),
		filepath.Join(s.HomeDir, ".t3", "userdata", "state.sqlite"),
		filepath.Join(s.appDataDir(), "T3Code", "userdata", "statev2.sqlite"),
		filepath.Join(s.appDataDir(), "T3Code", "userdata", "state.sqlite"),
		filepath.Join(s.localDataDir(), "T3Code", "userdata", "statev2.sqlite"),
	)
	var out []string
	for _, p := range candidates {
		if _, err := os.Stat(p); err == nil {
			out = append(out, p)
		}
	}
	return out
}

func (s *Scanner) almaRoots() []string {
	return uniquePaths(
		filepath.Join(s.HomeDir, "Library", "Application Support", "Alma"),
		filepath.Join(s.appDataDir(), "Alma"),
		filepath.Join(s.localDataDir(), "alma"),
		filepath.Join(s.HomeDir, ".alma"),
		filepath.Join(s.HomeDir, ".herdr"),
	)
}

func (s *Scanner) vsCodeStateDBs(appName string) []string {
	roots := uniquePaths(
		filepath.Join(s.HomeDir, "Library", "Application Support", appName, "User"),
		filepath.Join(s.appDataDir(), appName, "User"),
		filepath.Join(s.HomeDir, ".config", appName, "User"),
	)
	var dbs []string
	seen := make(map[string]bool)
	for _, root := range roots {
		globalDB := filepath.Join(root, "globalStorage", "state.vscdb")
		if _, err := os.Stat(globalDB); err == nil && !seen[globalDB] {
			seen[globalDB] = true
			dbs = append(dbs, globalDB)
		}
		for _, wsDB := range safeGlob(filepath.Join(root, "workspaceStorage", "*", "state.vscdb")) {
			if !seen[wsDB] {
				seen[wsDB] = true
				dbs = append(dbs, wsDB)
			}
		}
	}
	return dbs
}

func walkByExt(root string, exts ...string) []string {
	if _, err := os.Stat(root); err != nil {
		return nil
	}
	extSet := make(map[string]bool, len(exts))
	for _, e := range exts {
		extSet[strings.ToLower(e)] = true
	}
	var out []string
	_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			switch d.Name() {
			case "embedding-models", "node_modules", ".alma-snapshots", ".cache", "Cache", "GPUCache", "Code Cache":
				return filepath.SkipDir
			}
			return nil
		}
		if extSet[strings.ToLower(filepath.Ext(d.Name()))] {
			out = append(out, path)
		}
		return nil
	})
	return out
}

func safeGlob(pattern string) []string {
	matches, err := filepath.Glob(pattern)
	if err != nil {
		return nil
	}
	return matches
}

func uniquePaths(paths ...string) []string {
	seen := make(map[string]bool, len(paths))
	out := make([]string, 0, len(paths))
	for _, p := range paths {
		clean := filepath.Clean(p)
		if !seen[clean] {
			seen[clean] = true
			out = append(out, clean)
		}
	}
	return out
}
