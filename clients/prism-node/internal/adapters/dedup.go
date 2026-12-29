// SPDX-License-Identifier: MIT
package adapters

import (
	"crypto/sha256"
	"encoding/hex"
	"path/filepath"
	"strings"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

const dedupStartWindowMs = 15_000

type dedupMeta struct {
	idx          int
	normPath     string
	firstHash    string
	rawLower     string
	titleLower   string
	toolSumLower string
}

// DeduplicateOrchestrators merges t3code/alma orchestrator sessions with their
// underlying codex/claude worker sessions on the same node_id.
func DeduplicateOrchestrators(sessions []protocol.CanonicalSession) []protocol.CanonicalSession {
	if len(sessions) <= 1 {
		return sessions
	}

	orchestrators := make([]dedupMeta, 0)
	workers := make([]dedupMeta, 0)
	for i := range sessions {
		s := &sessions[i]
		switch s.Tool {
		case protocol.ToolT3Code, protocol.ToolAlma:
			orchestrators = append(orchestrators, dedupMeta{
				idx:          i,
				normPath:     normalizeProjectPath(s.ProjectPath),
				firstHash:    firstPromptHash(s),
				rawLower:     strings.ToLower(s.RawSessionID),
				titleLower:   strings.ToLower(s.Title),
				toolSumLower: joinToolSummaryLower(s.Turns),
			})
		case protocol.ToolCodex, protocol.ToolClaude, protocol.ToolAntigravity:
			workers = append(workers, dedupMeta{
				idx:       i,
				normPath:  normalizeProjectPath(s.ProjectPath),
				firstHash: firstPromptHash(s),
				rawLower:  strings.ToLower(s.RawSessionID),
			})
		}
	}
	if len(orchestrators) == 0 || len(workers) == 0 {
		return sessions
	}

	drop := make(map[int]bool)
	for _, om := range orchestrators {
		orch := &sessions[om.idx]
		bestWI := -1
		for _, wm := range workers {
			if drop[wm.idx] {
				continue
			}
			w := &sessions[wm.idx]
			if w.NodeID != orch.NodeID {
				continue
			}
			// Rule 1: explicit child session ID match (e.g., orchestrator stores raw ID matching child).
			if om.rawLower != "" && wm.rawLower != "" &&
				(om.rawLower == wm.rawLower ||
					strings.Contains(om.titleLower, wm.rawLower) ||
					(len(wm.rawLower) >= 8 && strings.Contains(om.toolSumLower, wm.rawLower))) {
				bestWI = wm.idx
				break
			}
			// Rule 2: same normalized project path, matching first prompt hash, started within 15s.
			if matchHeuristicPrecomp(om, wm, orch.StartedAtMs, w.StartedAtMs) {
				bestWI = wm.idx
				break
			}
		}
		if bestWI < 0 {
			continue
		}
		mergeIntoWorker(&sessions[bestWI], orch)
		drop[om.idx] = true
	}

	out := make([]protocol.CanonicalSession, 0, len(sessions)-len(drop))
	for i, s := range sessions {
		if drop[i] {
			continue
		}
		out = append(out, s)
	}
	return out
}

// filterAlreadyMergedOrchestrators drops orchestrator sessions (t3code/alma) during
// incremental scans when they already correspond to an existing persisted worker session
// on the same node_id (without needing to reload worker turns from disk).
func filterAlreadyMergedOrchestrators(sessions []protocol.CanonicalSession, existingWorkers []protocol.CanonicalSession) []protocol.CanonicalSession {
	if len(sessions) == 0 || len(existingWorkers) == 0 {
		return sessions
	}
	type workerRef struct {
		nodeID   string
		rawLower string
		viaOrch  string
		normPath string
		startMs  int64
	}
	refs := make([]workerRef, 0, len(existingWorkers))
	for _, w := range existingWorkers {
		refs = append(refs, workerRef{
			nodeID:   w.NodeID,
			rawLower: strings.ToLower(w.RawSessionID),
			viaOrch:  strings.ToLower(w.ViaOrchestrator),
			normPath: normalizeProjectPath(w.ProjectPath),
			startMs:  w.StartedAtMs,
		})
	}

	out := make([]protocol.CanonicalSession, 0, len(sessions))
	for _, s := range sessions {
		if s.Tool != protocol.ToolT3Code && s.Tool != protocol.ToolAlma {
			out = append(out, s)
			continue
		}
		rawLower := strings.ToLower(s.RawSessionID)
		titleLower := strings.ToLower(s.Title)
		toolSumLower := joinToolSummaryLower(s.Turns)
		normPath := normalizeProjectPath(s.ProjectPath)
		orchTool := strings.ToLower(s.Tool)
		merged := false
		for _, wr := range refs {
			if wr.nodeID != s.NodeID {
				continue
			}
			// Explicit child session ID match.
			if rawLower != "" && wr.rawLower != "" &&
				(rawLower == wr.rawLower ||
					strings.Contains(titleLower, wr.rawLower) ||
					(len(wr.rawLower) >= 8 && strings.Contains(toolSumLower, wr.rawLower))) {
				merged = true
				break
			}
			// Heuristic match against a worker already attributed to this orchestrator tool.
			if wr.viaOrch == orchTool && normPath != "" && wr.normPath == normPath {
				diff := s.StartedAtMs - wr.startMs
				if diff < 0 {
					diff = -diff
				}
				if diff <= dedupStartWindowMs {
					merged = true
					break
				}
			}
		}
		if !merged {
			out = append(out, s)
		}
	}
	return out
}

// deduplicateCached merges compact cachedSession summaries using precomputed
// normPath, firstHash, and toolSumLower without requiring full Turns in memory.
// Returns the deduplicated slice and a map from result index -> merged orchestrator input index.
func deduplicateCached(items []cachedSession) ([]cachedSession, map[int]int) {
	if len(items) <= 1 {
		return items, nil
	}

	orchestrators := make([]dedupMeta, 0)
	workers := make([]dedupMeta, 0)
	for i := range items {
		it := &items[i]
		switch it.summary.Tool {
		case protocol.ToolT3Code, protocol.ToolAlma:
			orchestrators = append(orchestrators, dedupMeta{
				idx:          i,
				normPath:     it.normPath,
				firstHash:    it.firstHash,
				rawLower:     strings.ToLower(it.summary.RawSessionID),
				titleLower:   strings.ToLower(it.summary.Title),
				toolSumLower: it.toolSumLower,
			})
		case protocol.ToolCodex, protocol.ToolClaude, protocol.ToolAntigravity:
			workers = append(workers, dedupMeta{
				idx:       i,
				normPath:  it.normPath,
				firstHash: it.firstHash,
				rawLower:  strings.ToLower(it.summary.RawSessionID),
			})
		}
	}
	if len(orchestrators) == 0 || len(workers) == 0 {
		return items, nil
	}

	drop := make(map[int]bool)
	mergedOrch := make(map[int]int) // worker input idx -> orchestrator input idx
	for _, om := range orchestrators {
		orch := &items[om.idx]
		bestWI := -1
		for _, wm := range workers {
			if drop[wm.idx] {
				continue
			}
			w := &items[wm.idx]
			if w.summary.NodeID != orch.summary.NodeID {
				continue
			}
			if om.rawLower != "" && wm.rawLower != "" &&
				(om.rawLower == wm.rawLower ||
					strings.Contains(om.titleLower, wm.rawLower) ||
					(len(wm.rawLower) >= 8 && strings.Contains(om.toolSumLower, wm.rawLower))) {
				bestWI = wm.idx
				break
			}
			if matchHeuristicPrecomp(om, wm, orch.summary.StartedAtMs, w.summary.StartedAtMs) {
				bestWI = wm.idx
				break
			}
		}
		if bestWI < 0 {
			continue
		}
		mergeCachedIntoWorker(&items[bestWI], orch)
		mergedOrch[bestWI] = om.idx
		drop[om.idx] = true
	}

	out := make([]cachedSession, 0, len(items)-len(drop))
	outMerged := make(map[int]int, len(mergedOrch))
	for i, it := range items {
		if drop[i] {
			continue
		}
		if oi, ok := mergedOrch[i]; ok {
			outMerged[len(out)] = oi
		}
		out = append(out, it)
	}
	return out, outMerged
}

func joinToolSummaryLower(turns []protocol.CanonicalTurn) string {
	var b strings.Builder
	for _, t := range turns {
		for _, ts := range t.ToolSummary {
			b.WriteString(strings.ToLower(ts))
			b.WriteByte(0)
		}
	}
	return b.String()
}

func matchHeuristicPrecomp(a, b dedupMeta, aStart, bStart int64) bool {
	if a.normPath == "" || b.normPath == "" || a.normPath != b.normPath {
		return false
	}
	if a.firstHash == "" || b.firstHash == "" || a.firstHash != b.firstHash {
		return false
	}
	diff := aStart - bStart
	if diff < 0 {
		diff = -diff
	}
	return diff <= dedupStartWindowMs
}

func normalizeProjectPath(p string) string {
	p = strings.TrimSpace(p)
	if p == "" {
		return ""
	}
	p = strings.ReplaceAll(p, "\\", "/")
	p = filepath.ToSlash(filepath.Clean(p))
	p = strings.TrimSuffix(p, "/")
	return strings.ToLower(p)
}

func firstPromptHash(s *protocol.CanonicalSession) string {
	for _, t := range s.Turns {
		fields := strings.Fields(strings.ToLower(t.UserText))
		if len(fields) == 0 {
			continue
		}
		txt := strings.Join(fields, " ")
		runes := []rune(txt)
		if len(runes) > 512 {
			txt = string(runes[:512])
		}
		sum := sha256.Sum256([]byte(txt))
		return hex.EncodeToString(sum[:8])
	}
	return ""
}

func mergeIntoWorker(worker, orch *protocol.CanonicalSession) {
	worker.ViaOrchestrator = orch.Tool
	if strings.TrimSpace(orch.Title) != "" {
		worker.Title = orch.Title
	}
	if worker.ProjectPath == "" && orch.ProjectPath != "" {
		worker.ProjectPath = orch.ProjectPath
		worker.ProjectName = orch.ProjectName
	}
	if worker.GitBranch == "" && orch.GitBranch != "" {
		worker.GitBranch = orch.GitBranch
	}
	if len(orch.Turns) > len(worker.Turns) || turnCharCount(orch.Turns) > turnCharCount(worker.Turns) {
		worker.Turns = orch.Turns
		worker.TurnCount = len(orch.Turns)
	}
	worker.Models = unionStrings(worker.Models, orch.Models)
	worker.TouchedFiles = unionStrings(worker.TouchedFiles, orch.TouchedFiles)
	if orch.StartedAtMs > 0 && (worker.StartedAtMs == 0 || orch.StartedAtMs < worker.StartedAtMs) {
		worker.StartedAtMs = orch.StartedAtMs
	}
	if orch.UpdatedAtMs > worker.UpdatedAtMs {
		worker.UpdatedAtMs = orch.UpdatedAtMs
	}
	worker.NormalizeSlices()
}

func mergeCachedIntoWorker(worker, orch *cachedSession) {
	worker.summary.ViaOrchestrator = orch.summary.Tool
	if strings.TrimSpace(orch.summary.Title) != "" {
		worker.summary.Title = orch.summary.Title
	}
	if worker.summary.ProjectPath == "" && orch.summary.ProjectPath != "" {
		worker.summary.ProjectPath = orch.summary.ProjectPath
		worker.summary.ProjectName = orch.summary.ProjectName
		worker.normPath = orch.normPath
	}
	if worker.summary.GitBranch == "" && orch.summary.GitBranch != "" {
		worker.summary.GitBranch = orch.summary.GitBranch
	}
	if orch.summary.TurnCount > worker.summary.TurnCount || orch.turnChars > worker.turnChars {
		worker.summary.TurnCount = orch.summary.TurnCount
		worker.turnChars = orch.turnChars
	}
	worker.summary.Models = unionStrings(worker.summary.Models, orch.summary.Models)
	worker.summary.TouchedFiles = unionStrings(worker.summary.TouchedFiles, orch.summary.TouchedFiles)
	if orch.summary.StartedAtMs > 0 && (worker.summary.StartedAtMs == 0 || orch.summary.StartedAtMs < worker.summary.StartedAtMs) {
		worker.summary.StartedAtMs = orch.summary.StartedAtMs
	}
	if orch.summary.UpdatedAtMs > worker.summary.UpdatedAtMs {
		worker.summary.UpdatedAtMs = orch.summary.UpdatedAtMs
	}
	worker.summary.Turns = nil
}

func turnCharCount(turns []protocol.CanonicalTurn) int {
	total := 0
	for _, t := range turns {
		total += len(t.UserText) + len(t.AssistantText)
	}
	return total
}

func unionStrings(a, b []string) []string {
	seen := make(map[string]bool, len(a)+len(b))
	out := make([]string, 0, len(a)+len(b))
	for _, s := range append(append([]string{}, a...), b...) {
		s = strings.TrimSpace(s)
		if s == "" || seen[s] {
			continue
		}
		seen[s] = true
		out = append(out, s)
	}
	return out
}
