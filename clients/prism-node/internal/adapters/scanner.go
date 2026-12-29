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
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

type parserKind uint8

const (
	parseKindJSONL parserKind = iota
	parseKindJSON
	parseKindAiderMD
	parseKindSQLiteOrch
	parseKindVSCodeDB
)

type fileStatSig struct {
	modTimeUnixNano int64
	mtimeMs         int64
	size            int64
	inode           uint64
	walExists       bool
	walModTimeNano  int64
	walMtimeMs      int64
	walSize         int64
}

// TailAppend carries newly appended turns from a JSONL file (Layer 3).
type TailAppend struct {
	GlobalID string
	NewTurns []protocol.CanonicalTurn
	Meta     store.SessionUpdateMeta
}

// IncrementalScanResult is returned by ScanIncremental / ScanDirtyPaths.
type IncrementalScanResult struct {
	Sessions       []protocol.CanonicalSession
	TailAppends    []TailAppend
	UpdatedCursors []store.ScanCursor
	SeenPaths      map[string]bool
	ScannedFiles   int
}

type cachedSession struct {
	summary       protocol.CanonicalSession // Turns is always nil; TurnCount is accurate
	sourcePath    string
	sourceTool    string
	kind          parserKind
	normPath      string
	firstHash     string
	toolSumLower  string
	turnChars     int
	searchSnippet string
}

type cacheEntry struct {
	sig      fileStatSig
	sessions []cachedSession
}

type scanJob struct {
	path string
	tool string
	kind parserKind
	info os.FileInfo
	sig  fileStatSig
}

type sessionLocator struct {
	workerPath  string
	workerTool  string
	workerKind  parserKind
	workerRawID string
	orchPath    string
	orchTool    string
	orchKind    parserKind
	orchRawID   string
}

type fileParseKey struct {
	path string
	tool string
	kind parserKind
}

// Scanner scans local AI coding tool session stores incrementally using an mtime+size
// (+ companion -wal for SQLite) cache that stores compact summaries only.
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
	sessionIndex  map[string]sessionLocator
	indexBuilt    bool
	lastScanCount int
	onParseFile   func(path string)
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
		sessionIndex:  make(map[string]sessionLocator),
	}
}

// ClearCache drops the incremental mtime+size cache so the next scan rereads all files.
func (s *Scanner) ClearCache() {
	s.mu.Lock()
	clear(s.fileCache)
	clear(s.sessionIndex)
	s.indexBuilt = false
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
	s.CustomDirs = cfg.EffectiveCustomDirs()
	s.ExcludedPaths = append([]string{}, cfg.ExcludedPaths...)
	clear(s.fileCache)
	clear(s.sessionIndex)
	s.indexBuilt = false
}

// DetectAvailableTools checks filesystem existence of each supported tool's session store.
func (s *Scanner) DetectAvailableTools(cfg *config.NodeConfig) map[string]bool {
	s.mu.Lock()
	homeDir := s.HomeDir
	customAider := append([]string(nil), s.CustomAider...)
	customDirs := append([]string(nil), s.CustomDirs...)
	s.mu.Unlock()

	if cfg != nil {
		customDirs = cfg.EffectiveCustomDirs()
	}

	out := make(map[string]bool, len(protocol.AllTools))
	out[protocol.ToolAntigravity] = pathExists(filepath.Join(homeDir, ".gemini", "antigravity", "brain"))
	out[protocol.ToolClaude] = pathExists(filepath.Join(homeDir, ".claude", "projects"))
	out[protocol.ToolCodex] = anyPathExists([]string{
		filepath.Join(homeDir, ".codex", "sessions"),
		filepath.Join(homeDir, ".codex", "archived_sessions"),
	})
	out[protocol.ToolT3Code] = len(s.t3CodeDBs()) > 0
	out[protocol.ToolAlma] = anyPathExists(s.almaRoots())
	out[protocol.ToolGemini] = pathExists(filepath.Join(homeDir, ".gemini", "tmp"))
	out[protocol.ToolOpenCode] = anyPathExists(s.openCodeRoots())
	out[protocol.ToolCursor] = len(s.vsCodeStateDBs("Cursor")) > 0
	out[protocol.ToolWindsurf] = len(s.vsCodeStateDBs("Windsurf")) > 0
	out[protocol.ToolPi] = pathExists(filepath.Join(homeDir, ".pi", "agent", "sessions"))
	out[protocol.ToolAmp] = anyPathExists(s.ampRoots())
	out[protocol.ToolHermes] = pathExists(filepath.Join(homeDir, ".hermes", "sessions"))

	aiderRoots := append([]string{homeDir}, customAider...)
	aiderRoots = append(aiderRoots, customDirs...)
	aiderDetected := false
	for _, root := range uniquePaths(aiderRoots...) {
		if pathExists(filepath.Join(root, ".aider.chat.history.md")) ||
			pathExists(filepath.Join(root, ".aider.chat.history.jsonl")) {
			aiderDetected = true
			break
		}
	}
	out[protocol.ToolAider] = aiderDetected
	out[protocol.ToolCustom] = anyPathExists(uniquePaths(customDirs...))
	return out
}

func pathExists(p string) bool {
	if strings.TrimSpace(p) == "" {
		return false
	}
	_, err := os.Stat(p)
	return err == nil
}

func anyPathExists(paths []string) bool {
	for _, p := range paths {
		if pathExists(p) {
			return true
		}
	}
	return false
}

// ListSessions implements protocol.SessionProvider.
func (s *Scanner) ListSessions(id *protocol.NodeIdentity) ([]protocol.CanonicalSession, error) {
	return s.Scan(id), nil
}

// ScanSummaries scans all enabled tool directories using the compact summary cache
// and returns deduplicated CanonicalSessions with Turns == nil and accurate TurnCount.
// Full conversation turns are never retained in memory.
func (s *Scanner) ScanSummaries(id *protocol.NodeIdentity) []protocol.CanonicalSession {
	s.mu.Lock()
	defer s.mu.Unlock()

	jobs := s.discoverJobs()
	seenPaths := make(map[string]bool, len(jobs))
	var uncached []int
	results := make([][]cachedSession, len(jobs))

	for i, job := range jobs {
		seenPaths[job.path] = true
		if cached, ok := s.fileCache[job.path]; ok && cached.sig == job.sig {
			results[i] = cached.sessions
		} else {
			uncached = append(uncached, i)
		}
	}

	redact := s.RedactSecrets
	runParallel(len(uncached), func(k int) {
		i := uncached[k]
		job := jobs[i]
		parsed, err := parseByKind(job.path, job.tool, job.kind, id, job.info, redact)
		if err != nil {
			return
		}
		compact := make([]cachedSession, 0, len(parsed))
		for _, sess := range parsed {
			compact = append(compact, makeCachedSession(sess, job.path, job.tool, job.kind))
		}
		results[i] = compact
	})

	for _, i := range uncached {
		job := jobs[i]
		if results[i] != nil {
			s.fileCache[job.path] = cacheEntry{
				sig:      job.sig,
				sessions: results[i],
			}
		}
	}
	for cachedPath := range s.fileCache {
		if !seenPaths[cachedPath] {
			delete(s.fileCache, cachedPath)
		}
	}

	collected := make([]cachedSession, 0, len(jobs))
	for _, list := range results {
		collected = append(collected, list...)
	}

	// Snapshot original slice before dedup mutates merged workers in place,
	// then deterministically deduplicate colliding GlobalIDs (e.g., forked/archived Codex rollouts).
	orig := make([]cachedSession, len(collected))
	copy(orig, collected)
	for i := range orig {
		orig[i].summary.Models = append([]string(nil), orig[i].summary.Models...)
		orig[i].summary.TouchedFiles = append([]string(nil), orig[i].summary.TouchedFiles...)
	}
	orig = deduplicateCachedByGlobalID(orig)

	var mergedOrch map[int]int
	deduped := orig
	if s.DedupEnabled {
		deduped, mergedOrch = deduplicateCached(orig)
	}

	// Rebuild O(1) session locator index for LoadSessionDetail(s).
	clear(s.sessionIndex)
	for i := range deduped {
		cs := &deduped[i]
		loc := sessionLocator{
			workerPath:  cs.sourcePath,
			workerTool:  cs.sourceTool,
			workerKind:  cs.kind,
			workerRawID: cs.summary.RawSessionID,
		}
		if oi, ok := mergedOrch[i]; ok {
			o := &orig[oi]
			loc.orchPath = o.sourcePath
			loc.orchTool = o.sourceTool
			loc.orchKind = o.kind
			loc.orchRawID = o.summary.RawSessionID
		}
		if cs.summary.GlobalID != "" {
			s.sessionIndex[cs.summary.GlobalID] = loc
		}
		if cs.summary.RawSessionID != "" {
			if _, exists := s.sessionIndex[cs.summary.RawSessionID]; !exists {
				s.sessionIndex[cs.summary.RawSessionID] = loc
			}
		}
	}
	s.indexBuilt = true

	var cutoffMs int64
	if s.Days > 0 {
		cutoffMs = time.Now().UnixMilli() - int64(s.Days)*86_400_000
	}
	excludedNorm := s.normalizedExcludedPaths()

	out := make([]protocol.CanonicalSession, 0, len(deduped))
	for _, cs := range deduped {
		sess := cs.summary
		if cutoffMs > 0 && sess.UpdatedAtMs < cutoffMs {
			continue
		}
		if isExcludedProject(sess.ProjectPath, excludedNorm) {
			continue
		}
		sess.Turns = nil
		if sess.Models == nil {
			sess.Models = []string{}
		}
		if sess.TouchedFiles == nil {
			sess.TouchedFiles = []string{}
		}
		out = append(out, sess)
	}
	s.lastScanCount = len(out)
	return out
}

// LoadSessionDetail re-parses only the single backing file (plus its merged orchestrator
// file, if any) for globalOrRawID and returns the full CanonicalSession with populated Turns.
func (s *Scanner) LoadSessionDetail(id *protocol.NodeIdentity, globalOrRawID string) (*protocol.CanonicalSession, bool) {
	req := strings.TrimSpace(globalOrRawID)
	if req == "" {
		return nil, false
	}
	res := s.LoadSessionDetails(id, []string{req})
	det, ok := res[req]
	return det, ok && det != nil
}

// LoadSessionDetails batch-loads full CanonicalSessions (with populated Turns) for all
// requested global/raw IDs, grouping by backing source file so each SQLite DB or JSONL file
// (whether referenced as workerPath or orchPath) is opened and parsed at most once per call.
func (s *Scanner) LoadSessionDetails(id *protocol.NodeIdentity, globalIDs []string) map[string]*protocol.CanonicalSession {
	out := make(map[string]*protocol.CanonicalSession)
	if len(globalIDs) == 0 {
		return out
	}

	s.mu.Lock()
	needBuild := !s.indexBuilt
	s.mu.Unlock()
	if needBuild {
		s.ScanSummaries(id)
	}

	s.mu.Lock()
	reqLocs := make(map[string]sessionLocator, len(globalIDs))
	uniqueKeys := make([]fileParseKey, 0)
	seenKeys := make(map[fileParseKey]bool)
	redact := s.RedactSecrets
	dedupEnabled := s.DedupEnabled
	parseHook := s.onParseFile
	for _, rawReq := range globalIDs {
		req := strings.TrimSpace(rawReq)
		if req == "" {
			continue
		}
		if _, dup := reqLocs[req]; dup {
			continue
		}
		loc, ok := s.sessionIndex[req]
		if !ok {
			continue
		}
		reqLocs[req] = loc
		wk := fileParseKey{path: loc.workerPath, tool: loc.workerTool, kind: loc.workerKind}
		if wk.path != "" && !seenKeys[wk] {
			seenKeys[wk] = true
			uniqueKeys = append(uniqueKeys, wk)
		}
		if dedupEnabled && loc.orchPath != "" {
			okKey := fileParseKey{path: loc.orchPath, tool: loc.orchTool, kind: loc.orchKind}
			if !seenKeys[okKey] {
				seenKeys[okKey] = true
				uniqueKeys = append(uniqueKeys, okKey)
			}
		}
	}
	s.mu.Unlock()

	if len(reqLocs) == 0 || len(uniqueKeys) == 0 {
		return out
	}

	parsedList := make([][]protocol.CanonicalSession, len(uniqueKeys))
	runParallel(len(uniqueKeys), func(i int) {
		key := uniqueKeys[i]
		info, err := os.Stat(key.path)
		if err != nil || info.IsDir() {
			return
		}
		if parseHook != nil {
			parseHook(key.path)
		}
		parsed, err := parseByKind(key.path, key.tool, key.kind, id, info, redact)
		if err != nil || len(parsed) == 0 {
			return
		}
		parsedList[i] = parsed
	})

	byFile := make(map[fileParseKey][]protocol.CanonicalSession, len(uniqueKeys))
	byFileGlobal := make(map[fileParseKey]map[string]int, len(uniqueKeys))
	byFileRaw := make(map[fileParseKey]map[string]int, len(uniqueKeys))
	for i, key := range uniqueKeys {
		parsed := parsedList[i]
		if len(parsed) == 0 {
			continue
		}
		byFile[key] = parsed
		gIdx := make(map[string]int, len(parsed))
		rIdx := make(map[string]int, len(parsed))
		for j := range parsed {
			if parsed[j].GlobalID != "" {
				if _, exists := gIdx[parsed[j].GlobalID]; !exists {
					gIdx[parsed[j].GlobalID] = j
				}
			}
			if parsed[j].RawSessionID != "" {
				if _, exists := rIdx[parsed[j].RawSessionID]; !exists {
					rIdx[parsed[j].RawSessionID] = j
				}
			}
		}
		byFileGlobal[key] = gIdx
		byFileRaw[key] = rIdx
	}

	for req, loc := range reqLocs {
		wk := fileParseKey{path: loc.workerPath, tool: loc.workerTool, kind: loc.workerKind}
		parsed := byFile[wk]
		if len(parsed) == 0 {
			continue
		}
		wIdx := -1
		if idx, ok := byFileGlobal[wk][req]; ok {
			wIdx = idx
		} else if loc.workerRawID != "" {
			if idx, ok := byFileRaw[wk][loc.workerRawID]; ok {
				wIdx = idx
			}
		}
		if wIdx < 0 && len(parsed) == 1 {
			wIdx = 0
		}
		if wIdx < 0 {
			continue
		}
		worker := cloneCanonicalSession(parsed[wIdx])

		if dedupEnabled && loc.orchPath != "" {
			okKey := fileParseKey{path: loc.orchPath, tool: loc.orchTool, kind: loc.orchKind}
			if oparsed := byFile[okKey]; len(oparsed) > 0 {
				if oIdx, ok := byFileRaw[okKey][loc.orchRawID]; ok {
					orch := cloneCanonicalSession(oparsed[oIdx])
					mergeIntoWorker(&worker, &orch)
				}
			}
		}

		worker.NormalizeSlices()
		out[req] = &worker
	}
	return out
}

func cloneCanonicalSession(s protocol.CanonicalSession) protocol.CanonicalSession {
	cp := s
	if s.Models != nil {
		cp.Models = append([]string(nil), s.Models...)
	}
	if s.TouchedFiles != nil {
		cp.TouchedFiles = append([]string(nil), s.TouchedFiles...)
	}
	if s.Turns != nil {
		turns := make([]protocol.CanonicalTurn, len(s.Turns))
		for i, t := range s.Turns {
			if t.ToolSummary != nil {
				t.ToolSummary = append([]string(nil), t.ToolSummary...)
			}
			turns[i] = t
		}
		cp.Turns = turns
	}
	return cp
}

func betterCanonicalSession(cand, cur protocol.CanonicalSession, candChars, curChars int, candPath, curPath string) bool {
	if cand.UpdatedAtMs != cur.UpdatedAtMs {
		return cand.UpdatedAtMs > cur.UpdatedAtMs
	}
	if cand.TurnCount != cur.TurnCount {
		return cand.TurnCount > cur.TurnCount
	}
	if candChars != curChars {
		return candChars > curChars
	}
	if candPath != curPath {
		return candPath < curPath
	}
	return cand.Title < cur.Title
}

func deduplicateCachedByGlobalID(items []cachedSession) []cachedSession {
	if len(items) <= 1 {
		return items
	}
	bestIdx := make(map[string]int, len(items))
	out := make([]cachedSession, 0, len(items))
	for _, it := range items {
		gid := it.summary.GlobalID
		if gid == "" {
			out = append(out, it)
			continue
		}
		if idx, exists := bestIdx[gid]; exists {
			if betterCanonicalSession(it.summary, out[idx].summary, it.turnChars, out[idx].turnChars, it.sourcePath, out[idx].sourcePath) {
				out[idx] = it
			}
			continue
		}
		bestIdx[gid] = len(out)
		out = append(out, it)
	}
	return out
}

func deduplicateFullByGlobalID(sessions []protocol.CanonicalSession, metas []cachedSession) ([]protocol.CanonicalSession, []cachedSession) {
	if len(sessions) <= 1 {
		return sessions, metas
	}
	bestIdx := make(map[string]int, len(sessions))
	outSess := make([]protocol.CanonicalSession, 0, len(sessions))
	outMeta := make([]cachedSession, 0, len(metas))
	for i := range sessions {
		gid := sessions[i].GlobalID
		if gid == "" {
			outSess = append(outSess, sessions[i])
			outMeta = append(outMeta, metas[i])
			continue
		}
		if idx, exists := bestIdx[gid]; exists {
			if betterCanonicalSession(sessions[i], outSess[idx], metas[i].turnChars, outMeta[idx].turnChars, metas[i].sourcePath, outMeta[idx].sourcePath) {
				outSess[idx] = sessions[i]
				outMeta[idx] = metas[i]
			}
			continue
		}
		bestIdx[gid] = len(outSess)
		outSess = append(outSess, sessions[i])
		outMeta = append(outMeta, metas[i])
	}
	return outSess, outMeta
}

// Scan scans all enabled tool directories and returns full deduplicated canonical sessions
// with populated Turns. Compact summaries are stored in fileCache (full turns are NOT kept in RAM).
func (s *Scanner) Scan(id *protocol.NodeIdentity) []protocol.CanonicalSession {
	s.mu.Lock()
	defer s.mu.Unlock()

	var cutoffMs int64
	if s.Days > 0 {
		cutoffMs = time.Now().UnixMilli() - int64(s.Days)*86_400_000
	}

	jobs := s.discoverJobs()
	seenPaths := make(map[string]bool, len(jobs))
	parsedPerJob := make([][]protocol.CanonicalSession, len(jobs))
	redact := s.RedactSecrets

	for _, job := range jobs {
		seenPaths[job.path] = true
	}

	runParallel(len(jobs), func(i int) {
		job := jobs[i]
		if s.onParseFile != nil {
			s.onParseFile(job.path)
		}
		parsed, err := parseByKind(job.path, job.tool, job.kind, id, job.info, redact)
		if err != nil {
			return
		}
		parsedPerJob[i] = parsed
	})

	var collected []protocol.CanonicalSession
	var collectedMeta []cachedSession
	for i, job := range jobs {
		parsed := parsedPerJob[i]
		if parsed == nil {
			continue
		}
		compact := make([]cachedSession, 0, len(parsed))
		for _, sess := range parsed {
			compact = append(compact, makeCachedSession(sess, job.path, job.tool, job.kind))
		}
		s.fileCache[job.path] = cacheEntry{
			sig:      job.sig,
			sessions: compact,
		}
		collected = append(collected, parsed...)
		collectedMeta = append(collectedMeta, compact...)
	}

	// Prune deleted files from cache.
	for cachedPath := range s.fileCache {
		if !seenPaths[cachedPath] {
			delete(s.fileCache, cachedPath)
		}
	}

	// Deterministically deduplicate colliding GlobalIDs before orchestrator merging & indexing.
	collected, collectedMeta = deduplicateFullByGlobalID(collected, collectedMeta)

	// Also refresh sessionIndex from compact summaries so LoadSessionDetail(s) works immediately after Scan.
	orig := make([]cachedSession, len(collectedMeta))
	copy(orig, collectedMeta)
	for i := range orig {
		orig[i].summary.Models = append([]string(nil), orig[i].summary.Models...)
		orig[i].summary.TouchedFiles = append([]string(nil), orig[i].summary.TouchedFiles...)
	}
	var mergedOrch map[int]int
	dedupedMeta := orig
	if s.DedupEnabled {
		dedupedMeta, mergedOrch = deduplicateCached(orig)
	}
	clear(s.sessionIndex)
	for i := range dedupedMeta {
		cs := &dedupedMeta[i]
		loc := sessionLocator{
			workerPath:  cs.sourcePath,
			workerTool:  cs.sourceTool,
			workerKind:  cs.kind,
			workerRawID: cs.summary.RawSessionID,
		}
		if oi, ok := mergedOrch[i]; ok {
			o := &orig[oi]
			loc.orchPath = o.sourcePath
			loc.orchTool = o.sourceTool
			loc.orchKind = o.kind
			loc.orchRawID = o.summary.RawSessionID
		}
		if cs.summary.GlobalID != "" {
			s.sessionIndex[cs.summary.GlobalID] = loc
		}
		if cs.summary.RawSessionID != "" {
			if _, exists := s.sessionIndex[cs.summary.RawSessionID]; !exists {
				s.sessionIndex[cs.summary.RawSessionID] = loc
			}
		}
	}
	s.indexBuilt = true

	if s.DedupEnabled {
		collected = DeduplicateOrchestrators(collected)
	}

	excludedNorm := s.normalizedExcludedPaths()

	out := make([]protocol.CanonicalSession, 0, len(collected))
	for _, sess := range collected {
		if cutoffMs > 0 && sess.UpdatedAtMs < cutoffMs {
			continue
		}
		if isExcludedProject(sess.ProjectPath, excludedNorm) {
			continue
		}
		sess.NormalizeSlices()
		out = append(out, sess)
	}
	s.lastScanCount = len(out)
	return out
}

// WatchedRoots returns existing local root directories that should be monitored
// by FileWatcher for Layer 1 targeted incremental scanning.
func (s *Scanner) WatchedRoots() []string {
	s.mu.Lock()
	defer s.mu.Unlock()

	var candidates []string
	if s.enabled(protocol.ToolAntigravity) {
		candidates = append(candidates, filepath.Join(s.HomeDir, ".gemini", "antigravity", "brain"))
	}
	if s.enabled(protocol.ToolClaude) {
		candidates = append(candidates, filepath.Join(s.HomeDir, ".claude", "projects"))
	}
	if s.enabled(protocol.ToolCodex) {
		candidates = append(candidates,
			filepath.Join(s.HomeDir, ".codex", "sessions"),
			filepath.Join(s.HomeDir, ".codex", "archived_sessions"),
		)
	}
	if s.enabled(protocol.ToolGemini) {
		candidates = append(candidates, filepath.Join(s.HomeDir, ".gemini", "tmp"))
	}
	if s.enabled(protocol.ToolOpenCode) {
		candidates = append(candidates, s.openCodeRoots()...)
	}
	if s.enabled(protocol.ToolPi) {
		candidates = append(candidates, filepath.Join(s.HomeDir, ".pi", "agent", "sessions"))
	}
	if s.enabled(protocol.ToolAmp) {
		candidates = append(candidates, s.ampRoots()...)
	}
	if s.enabled(protocol.ToolHermes) {
		candidates = append(candidates, filepath.Join(s.HomeDir, ".hermes", "sessions"))
	}
	if s.enabled(protocol.ToolAider) {
		candidates = append(candidates, s.HomeDir)
		candidates = append(candidates, s.CustomAider...)
		candidates = append(candidates, s.CustomDirs...)
	}
	candidates = append(candidates, s.CustomDirs...)
	if s.enabled(protocol.ToolT3Code) {
		for _, db := range s.t3CodeDBs() {
			candidates = append(candidates, filepath.Dir(db))
		}
	}
	if s.enabled(protocol.ToolAlma) {
		candidates = append(candidates, s.almaRoots()...)
	}
	if s.enabled(protocol.ToolCursor) {
		for _, db := range s.vsCodeStateDBs("Cursor") {
			candidates = append(candidates, filepath.Dir(db))
		}
	}
	if s.enabled(protocol.ToolWindsurf) {
		for _, db := range s.vsCodeStateDBs("Windsurf") {
			candidates = append(candidates, filepath.Dir(db))
		}
	}
	return normalizeWatchRoots(candidates)
}

func cursorMatchesSig(cur store.ScanCursor, ok bool, sig fileStatSig, kind parserKind) bool {
	if !ok {
		return false
	}
	if cur.MtimeMs != sig.mtimeMs || cur.SizeBytes != sig.size {
		return false
	}
	if kind == parseKindSQLiteOrch || kind == parseKindVSCodeDB {
		if cur.WalMtimeMs != sig.walMtimeMs || cur.WalSizeBytes != sig.walSize {
			return false
		}
	}
	if cur.FileInode != 0 && sig.inode != 0 && cur.FileInode != sig.inode {
		return false
	}
	return true
}

func matchesDirtyPath(jobPath string, dirtyNorm []string, isSQLite bool) bool {
	cleanJob := filepath.Clean(jobPath)
	walPath := cleanJob + "-wal"
	for _, dp := range dirtyNorm {
		if dp == cleanJob || (isSQLite && dp == walPath) {
			return true
		}
		if strings.HasPrefix(cleanJob, dp+string(os.PathSeparator)) {
			return true
		}
	}
	return false
}

// ScanDirtyPaths performs a targeted incremental scan limited to the reported dirty paths.
func (s *Scanner) ScanDirtyPaths(
	id *protocol.NodeIdentity,
	dirtyPaths []string,
	existingCursors map[string]store.ScanCursor,
	st *store.Store,
) IncrementalScanResult {
	return s.ScanIncremental(id, existingCursors, dirtyPaths, st, false)
}

// ScanIncremental performs a single-pass incremental scan (Layers 1, 2, and 3):
//   - Layer 1: when dirtyPaths != nil, only evaluates matching jobs.
//   - Layer 2: skips unchanged files using persistent scan_cursors (mtime/size/-wal/inode)
//     and parses changed files ONCE with full turns (no double-parse).
//   - Layer 3: uses JSONL tail-append for Antigravity/Claude/Codex/Pi when inode & offset
//     allow, and SQLite row watermark skipping when timestamps are available.
func (s *Scanner) ScanIncremental(
	id *protocol.NodeIdentity,
	existingCursors map[string]store.ScanCursor,
	dirtyPaths []string,
	st *store.Store,
	forceFullRescan bool,
) IncrementalScanResult {
	s.mu.Lock()
	defer s.mu.Unlock()

	var result IncrementalScanResult
	var cutoffMs int64
	if s.Days > 0 {
		cutoffMs = time.Now().UnixMilli() - int64(s.Days)*86_400_000
	}

	allJobs := s.discoverJobs()
	var jobs []scanJob
	if dirtyPaths != nil {
		if len(dirtyPaths) == 0 {
			return result
		}
		dirtyNorm := make([]string, 0, len(dirtyPaths))
		for _, dp := range dirtyPaths {
			dp = strings.TrimSpace(dp)
			if dp != "" {
				dirtyNorm = append(dirtyNorm, filepath.Clean(dp))
			}
		}
		if len(dirtyNorm) == 0 {
			return result
		}
		for _, job := range allJobs {
			isSQLite := job.kind == parseKindSQLiteOrch || job.kind == parseKindVSCodeDB
			if matchesDirtyPath(job.path, dirtyNorm, isSQLite) {
				jobs = append(jobs, job)
			}
		}
	} else {
		jobs = allJobs
		result.SeenPaths = make(map[string]bool, len(allJobs))
		for _, job := range allJobs {
			result.SeenPaths[job.path] = true
		}
	}

	if len(jobs) == 0 {
		return result
	}

	var existingUpdatedMs map[string]int64
	var existingWorkers []protocol.CanonicalSession
	if !forceFullRescan && st != nil {
		if list, err := st.AllSessions(id.NodeID); err == nil && len(list) > 0 {
			existingUpdatedMs = make(map[string]int64, len(list))
			for _, sess := range list {
				if sess.GlobalID != "" && sess.UpdatedAtMs > 0 {
					existingUpdatedMs[sess.GlobalID] = sess.UpdatedAtMs
				}
				switch sess.Tool {
				case protocol.ToolCodex, protocol.ToolClaude, protocol.ToolAntigravity:
					existingWorkers = append(existingWorkers, sess)
				}
			}
		}
	}

	var changedIdx []int
	for i, job := range jobs {
		if !forceFullRescan {
			if cached, ok := s.fileCache[job.path]; ok && cached.sig == job.sig {
				continue
			}
			cur, hasCur := existingCursors[job.path]
			if cursorMatchesSig(cur, hasCur, job.sig, job.kind) {
				continue
			}
		}
		changedIdx = append(changedIdx, i)
	}

	if len(changedIdx) == 0 {
		return result
	}

	type jobOutcome struct {
		sessions []protocol.CanonicalSession
		tail     *TailAppend
		cursor   store.ScanCursor
		hasCur   bool
		parsed   bool
	}
	outcomes := make([]jobOutcome, len(changedIdx))
	redact := s.RedactSecrets
	parseHook := s.onParseFile
	nowMs := time.Now().UnixMilli()

	runParallel(len(changedIdx), func(k int) {
		job := jobs[changedIdx[k]]
		out := jobOutcome{}
		if parseHook != nil {
			parseHook(job.path)
		}

		// Layer 3: JSONL tail-append fast path for supported append-only logs.
		if !forceFullRescan && job.kind == parseKindJSONL && isTailAppendTool(job.tool) {
			if cur, hasCur := existingCursors[job.path]; hasCur {
				if tail, newOff, ok := tailParseJSONLFile(job.path, job.tool, id, job.info, cur, job.sig.inode, st, redact); ok {
					out.tail = tail
					out.parsed = true
					out.hasCur = true
					out.cursor = store.ScanCursor{
						Path:         job.path,
						MtimeMs:      job.sig.mtimeMs,
						SizeBytes:    job.sig.size,
						LastOffset:   newOff,
						UpdatedAtMs:  nowMs,
						WalMtimeMs:   job.sig.walMtimeMs,
						WalSizeBytes: job.sig.walSize,
						FileInode:    job.sig.inode,
					}
					outcomes[k] = out
					return
				}
			}
		}

		// Layer 2/3 single-pass parse (with SQLite watermark skip when safe).
		var lastOffset int64
		var parsed []protocol.CanonicalSession
		var err error
		switch job.kind {
		case parseKindJSONL:
			var one *protocol.CanonicalSession
			one, lastOffset, err = parseJSONLFileWithOffset(job.path, job.tool, id, job.info, redact)
			if err == nil && one != nil {
				parsed = []protocol.CanonicalSession{*one}
			}
		case parseKindSQLiteOrch:
			wm := existingUpdatedMs
			if cur, hasCur := existingCursors[job.path]; forceFullRescan || (hasCur && (cur.SizeBytes > job.sig.size || cur.WalSizeBytes > job.sig.walSize)) {
				wm = nil
			}
			parsed, err = parseSQLiteOrchestratorDBIncremental(job.path, job.tool, id, job.info, redact, wm)
		case parseKindVSCodeDB:
			wm := existingUpdatedMs
			if cur, hasCur := existingCursors[job.path]; forceFullRescan || (hasCur && (cur.SizeBytes > job.sig.size || cur.WalSizeBytes > job.sig.walSize)) {
				wm = nil
			}
			parsed, err = parseVSCodeStateDBIncremental(job.path, job.tool, id, job.info, redact, wm)
		default:
			parsed, err = parseByKind(job.path, job.tool, job.kind, id, job.info, redact)
		}
		if err != nil {
			outcomes[k] = out
			return
		}

		out.sessions = parsed
		out.parsed = true
		out.hasCur = true
		out.cursor = store.ScanCursor{
			Path:         job.path,
			MtimeMs:      job.sig.mtimeMs,
			SizeBytes:    job.sig.size,
			LastOffset:   lastOffset,
			UpdatedAtMs:  nowMs,
			WalMtimeMs:   job.sig.walMtimeMs,
			WalSizeBytes: job.sig.walSize,
			FileInode:    job.sig.inode,
		}
		outcomes[k] = out
	})

	var fullSessions []protocol.CanonicalSession
	for k, out := range outcomes {
		if !out.parsed {
			continue
		}
		result.ScannedFiles++
		job := jobs[changedIdx[k]]
		if out.hasCur {
			result.UpdatedCursors = append(result.UpdatedCursors, out.cursor)
		}
		if out.tail != nil {
			result.TailAppends = append(result.TailAppends, *out.tail)
			if entry, ok := s.fileCache[job.path]; ok {
				entry.sig = job.sig
				s.fileCache[job.path] = entry
			}
			continue
		}
		if out.sessions != nil {
			compact := make([]cachedSession, 0, len(out.sessions))
			for _, sess := range out.sessions {
				compact = append(compact, makeCachedSession(sess, job.path, job.tool, job.kind))
			}
			s.fileCache[job.path] = cacheEntry{
				sig:      job.sig,
				sessions: compact,
			}
			fullSessions = append(fullSessions, out.sessions...)
		} else {
			// Empty/watermarked-out parse: still record cursor so unchanged file is skipped next time.
			if _, ok := s.fileCache[job.path]; !ok {
				s.fileCache[job.path] = cacheEntry{sig: job.sig}
			}
		}
	}

	if dirtyPaths == nil {
		for cachedPath := range s.fileCache {
			if !result.SeenPaths[cachedPath] {
				delete(s.fileCache, cachedPath)
			}
		}
	}

	if s.DedupEnabled && len(fullSessions) > 1 {
		fullSessions = DeduplicateOrchestrators(fullSessions)
	}
	if s.DedupEnabled && len(existingWorkers) > 0 && len(fullSessions) > 0 {
		fullSessions = filterAlreadyMergedOrchestrators(fullSessions, existingWorkers)
	}

	excludedNorm := s.normalizedExcludedPaths()
	for _, sess := range fullSessions {
		if cutoffMs > 0 && sess.UpdatedAtMs < cutoffMs {
			continue
		}
		if isExcludedProject(sess.ProjectPath, excludedNorm) {
			continue
		}
		sess.NormalizeSlices()
		result.Sessions = append(result.Sessions, sess)
	}
	return result
}

func (s *Scanner) discoverJobs() []scanJob {
	var jobs []scanJob
	addJob := func(path, tool string, kind parserKind) {
		info, err := os.Stat(path)
		if err != nil || info.IsDir() || info.Size() == 0 {
			return
		}
		sig := fileStatSig{
			modTimeUnixNano: info.ModTime().UnixNano(),
			mtimeMs:         info.ModTime().UnixMilli(),
			size:            info.Size(),
			inode:           fileInode(info),
		}
		if kind == parseKindSQLiteOrch || kind == parseKindVSCodeDB {
			if wi, werr := os.Stat(path + "-wal"); werr == nil && !wi.IsDir() {
				sig.walExists = true
				sig.walModTimeNano = wi.ModTime().UnixNano()
				sig.walMtimeMs = wi.ModTime().UnixMilli()
				sig.walSize = wi.Size()
			}
		}
		jobs = append(jobs, scanJob{
			path: path,
			tool: tool,
			kind: kind,
			info: info,
			sig:  sig,
		})
	}

	// JSONL & JSON based tools.
	if s.enabled(protocol.ToolAntigravity) {
		// Direct 1-level lookup under brain/<convID>/.system_generated/logs/transcript.jsonl
		// (never recurses into scratch/, artifacts/, or screenshots).
		brainDir := filepath.Join(s.HomeDir, ".gemini", "antigravity", "brain")
		if entries, err := os.ReadDir(brainDir); err == nil {
			for _, e := range entries {
				if !e.IsDir() {
					continue
				}
				p := filepath.Join(brainDir, e.Name(), ".system_generated", "logs", "transcript.jsonl")
				addJob(p, protocol.ToolAntigravity, parseKindJSONL)
			}
		}
	}
	if s.enabled(protocol.ToolClaude) {
		for _, p := range walkByExt(filepath.Join(s.HomeDir, ".claude", "projects"), ".jsonl") {
			addJob(p, protocol.ToolClaude, parseKindJSONL)
		}
	}
	if s.enabled(protocol.ToolCodex) {
		for _, root := range []string{
			filepath.Join(s.HomeDir, ".codex", "sessions"),
			filepath.Join(s.HomeDir, ".codex", "archived_sessions"),
		} {
			for _, p := range walkByExt(root, ".jsonl") {
				addJob(p, protocol.ToolCodex, parseKindJSONL)
			}
		}
	}
	if s.enabled(protocol.ToolGemini) {
		pattern := filepath.Join(s.HomeDir, ".gemini", "tmp", "*", "chats", "session-*.json")
		for _, p := range safeGlob(pattern) {
			addJob(p, protocol.ToolGemini, parseKindJSON)
		}
	}
	if s.enabled(protocol.ToolOpenCode) {
		for _, root := range s.openCodeRoots() {
			for _, p := range walkByExt(root, ".json", ".jsonl") {
				if strings.HasSuffix(p, ".jsonl") {
					addJob(p, protocol.ToolOpenCode, parseKindJSONL)
				} else {
					addJob(p, protocol.ToolOpenCode, parseKindJSON)
				}
			}
		}
	}
	if s.enabled(protocol.ToolPi) {
		for _, p := range walkByExt(filepath.Join(s.HomeDir, ".pi", "agent", "sessions"), ".jsonl") {
			addJob(p, protocol.ToolPi, parseKindJSONL)
		}
	}
	if s.enabled(protocol.ToolAmp) {
		for _, root := range s.ampRoots() {
			for _, p := range walkByExt(root, ".json", ".jsonl") {
				if strings.HasSuffix(p, ".jsonl") {
					addJob(p, protocol.ToolAmp, parseKindJSONL)
				} else {
					addJob(p, protocol.ToolAmp, parseKindJSON)
				}
			}
		}
	}
	if s.enabled(protocol.ToolHermes) {
		for _, p := range walkByExt(filepath.Join(s.HomeDir, ".hermes", "sessions"), ".jsonl", ".json") {
			if strings.HasSuffix(p, ".jsonl") {
				addJob(p, protocol.ToolHermes, parseKindJSONL)
			} else {
				addJob(p, protocol.ToolHermes, parseKindJSON)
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
					addJob(p, protocol.ToolAider, parseKindJSONL)
				} else {
					addJob(p, protocol.ToolAider, parseKindAiderMD)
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
				addJob(p, protocol.ToolCustom, parseKindJSONL)
			} else {
				addJob(p, protocol.ToolCustom, parseKindJSON)
			}
		}
	}

	// SQLite-backed tools.
	if s.enabled(protocol.ToolT3Code) {
		for _, p := range s.t3CodeDBs() {
			addJob(p, protocol.ToolT3Code, parseKindSQLiteOrch)
		}
	}
	if s.enabled(protocol.ToolAlma) {
		for _, root := range s.almaRoots() {
			for _, p := range walkByExt(root, ".sqlite", ".db", ".sqlite3", ".jsonl") {
				if strings.HasSuffix(strings.ToLower(p), ".jsonl") {
					addJob(p, protocol.ToolAlma, parseKindJSONL)
				} else {
					addJob(p, protocol.ToolAlma, parseKindSQLiteOrch)
				}
			}
		}
	}
	if s.enabled(protocol.ToolCursor) {
		for _, p := range s.vsCodeStateDBs("Cursor") {
			addJob(p, protocol.ToolCursor, parseKindVSCodeDB)
		}
	}
	if s.enabled(protocol.ToolWindsurf) {
		for _, p := range s.vsCodeStateDBs("Windsurf") {
			addJob(p, protocol.ToolWindsurf, parseKindVSCodeDB)
		}
	}
	return jobs
}

func parseByKind(path, tool string, kind parserKind, id *protocol.NodeIdentity, info os.FileInfo, redact bool) ([]protocol.CanonicalSession, error) {
	switch kind {
	case parseKindJSONL:
		one, err := parseJSONLFile(path, tool, id, info, redact)
		if err != nil || one == nil {
			return nil, err
		}
		return []protocol.CanonicalSession{*one}, nil
	case parseKindJSON:
		one, err := parseJSONSessionFile(path, tool, id, info, redact)
		if err != nil || one == nil {
			return nil, err
		}
		return []protocol.CanonicalSession{*one}, nil
	case parseKindAiderMD:
		one, err := parseAiderMarkdown(path, id, info, redact)
		if err != nil || one == nil {
			return nil, err
		}
		return []protocol.CanonicalSession{*one}, nil
	case parseKindSQLiteOrch:
		return parseSQLiteOrchestratorDB(path, tool, id, info, redact)
	case parseKindVSCodeDB:
		return parseVSCodeStateDB(path, tool, id, info, redact)
	default:
		return nil, nil
	}
}

func makeCachedSession(sess protocol.CanonicalSession, path, tool string, kind parserKind) cachedSession {
	turnChars := turnCharCount(sess.Turns)
	fhash := firstPromptHash(&sess)
	var toolSumLower string
	if sess.Tool == protocol.ToolT3Code || sess.Tool == protocol.ToolAlma {
		toolSumLower = joinToolSummaryLower(sess.Turns)
	}
	snippet := buildSearchSnippet(sess.Turns, 512)
	turnCount := sess.TurnCount
	if turnCount == 0 {
		turnCount = len(sess.Turns)
	}
	summary := sess
	summary.TurnCount = turnCount
	summary.Turns = nil
	if summary.Models == nil {
		summary.Models = []string{}
	}
	if summary.TouchedFiles == nil {
		summary.TouchedFiles = []string{}
	}
	return cachedSession{
		summary:       summary,
		sourcePath:    path,
		sourceTool:    tool,
		kind:          kind,
		normPath:      normalizeProjectPath(sess.ProjectPath),
		firstHash:     fhash,
		toolSumLower:  toolSumLower,
		turnChars:     turnChars,
		searchSnippet: snippet,
	}
}

func buildSearchSnippet(turns []protocol.CanonicalTurn, maxRunes int) string {
	var b strings.Builder
	remaining := maxRunes
	for _, t := range turns {
		if remaining <= 0 {
			break
		}
		if u := strings.TrimSpace(t.UserText); u != "" {
			if b.Len() > 0 {
				b.WriteByte(' ')
			}
			r := []rune(strings.ToLower(u))
			if len(r) > remaining {
				r = r[:remaining]
			}
			b.WriteString(string(r))
			remaining -= len(r)
		}
		if remaining <= 0 {
			break
		}
		if a := strings.TrimSpace(t.AssistantText); a != "" {
			if b.Len() > 0 {
				b.WriteByte(' ')
			}
			r := []rune(strings.ToLower(a))
			if len(r) > remaining {
				r = r[:remaining]
			}
			b.WriteString(string(r))
			remaining -= len(r)
		}
	}
	return b.String()
}

func runParallel(n int, fn func(i int)) {
	if n <= 0 {
		return
	}
	if n == 1 {
		fn(0)
		return
	}
	workers := runtime.NumCPU()
	if workers > 4 {
		workers = 4
	}
	if workers > n {
		workers = n
	}
	if workers <= 1 {
		for i := 0; i < n; i++ {
			fn(i)
		}
		return
	}
	jobs := make(chan int, n)
	for i := 0; i < n; i++ {
		jobs <- i
	}
	close(jobs)
	var wg sync.WaitGroup
	wg.Add(workers)
	for w := 0; w < workers; w++ {
		go func() {
			defer wg.Done()
			for idx := range jobs {
				fn(idx)
			}
		}()
	}
	wg.Wait()
}

func (s *Scanner) normalizedExcludedPaths() []string {
	if len(s.ExcludedPaths) == 0 {
		return nil
	}
	out := make([]string, 0, len(s.ExcludedPaths))
	for _, p := range s.ExcludedPaths {
		if n := normalizeProjectPath(p); n != "" {
			out = append(out, n)
		}
	}
	return out
}

func isExcludedProject(projPath string, excludedNorm []string) bool {
	if len(excludedNorm) == 0 || projPath == "" {
		return false
	}
	normProj := normalizeProjectPath(projPath)
	for _, pre := range excludedNorm {
		if normProj == pre || strings.HasPrefix(normProj, pre+"/") {
			return true
		}
	}
	return false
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
