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

// DeduplicateOrchestrators merges t3code/alma orchestrator sessions with their
// underlying codex/claude worker sessions on the same node_id.
func DeduplicateOrchestrators(sessions []protocol.CanonicalSession) []protocol.CanonicalSession {
	if len(sessions) <= 1 {
		return sessions
	}

	orchestrators := make([]int, 0)
	workers := make([]int, 0)
	for i := range sessions {
		switch sessions[i].Tool {
		case protocol.ToolT3Code, protocol.ToolAlma:
			orchestrators = append(orchestrators, i)
		case protocol.ToolCodex, protocol.ToolClaude, protocol.ToolAntigravity:
			workers = append(workers, i)
		}
	}
	if len(orchestrators) == 0 || len(workers) == 0 {
		return sessions
	}

	drop := make(map[int]bool)
	for _, oi := range orchestrators {
		orch := &sessions[oi]
		bestWI := -1
		for _, wi := range workers {
			if drop[wi] {
				continue
			}
			w := &sessions[wi]
			if w.NodeID != orch.NodeID {
				continue
			}
			// Rule 1: explicit child session ID match (e.g., orchestrator stores raw ID matching child).
			if orch.RawSessionID != "" && w.RawSessionID != "" &&
				(orch.RawSessionID == w.RawSessionID ||
					strings.Contains(strings.ToLower(orch.Title), strings.ToLower(w.RawSessionID)) ||
					sessionMentionsID(orch, w.RawSessionID)) {
				bestWI = wi
				break
			}
			// Rule 2: same normalized project path, matching first prompt hash, started within 15s.
			if matchHeuristic(orch, w) {
				bestWI = wi
				break
			}
		}
		if bestWI < 0 {
			continue
		}
		mergeIntoWorker(&sessions[bestWI], orch)
		drop[oi] = true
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

func sessionMentionsID(orch *protocol.CanonicalSession, childID string) bool {
	if len(childID) < 8 {
		return false
	}
	lower := strings.ToLower(childID)
	for _, t := range orch.Turns {
		for _, ts := range t.ToolSummary {
			if strings.Contains(strings.ToLower(ts), lower) {
				return true
			}
		}
	}
	return false
}

func matchHeuristic(a, b *protocol.CanonicalSession) bool {
	pa := normalizeProjectPath(a.ProjectPath)
	pb := normalizeProjectPath(b.ProjectPath)
	if pa == "" || pb == "" || pa != pb {
		return false
	}
	ha := firstPromptHash(a)
	hb := firstPromptHash(b)
	if ha == "" || hb == "" || ha != hb {
		return false
	}
	diff := a.StartedAtMs - b.StartedAtMs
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
